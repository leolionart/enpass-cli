package enpass

import (
	"crypto/hmac"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base32"
	"encoding/binary"
	"hash"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/pkg/errors"
)

// TOTP is a one-time code and how long it stays valid.
type TOTP struct {
	Code      string `json:"code"`
	Remaining int    `json:"remaining"`
	Period    int    `json:"period"`
}

type totpSecret struct {
	key    []byte
	digits int
	period int
	algo   func() hash.Hash
}

// parseTOTP accepts an otpauth:// URI or a bare base32 secret (RFC 6238).
func parseTOTP(raw string) (totpSecret, error) {
	secret := totpSecret{digits: 6, period: 30, algo: sha1.New}
	text := strings.TrimSpace(raw)

	if strings.HasPrefix(strings.ToLower(text), "otpauth://") {
		uri, err := url.Parse(text)
		if err != nil || !strings.EqualFold(uri.Host, "totp") {
			return secret, errors.New("only time-based one-time codes are supported")
		}
		query := uri.Query()
		text = query.Get("secret")
		if n, err := strconv.Atoi(query.Get("digits")); err == nil && n >= 6 && n <= 8 {
			secret.digits = n
		}
		if n, err := strconv.Atoi(query.Get("period")); err == nil && n > 0 && n <= 300 {
			secret.period = n
		}
		switch strings.ToUpper(query.Get("algorithm")) {
		case "SHA256":
			secret.algo = sha256.New
		case "SHA512":
			secret.algo = sha512.New
		}
	}

	text = strings.ToUpper(strings.NewReplacer(" ", "", "-", "", "=", "").Replace(text))
	key, err := base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(text)
	if err != nil || len(key) == 0 {
		return secret, errors.New("the one-time code secret is not valid base32")
	}
	secret.key = key
	return secret, nil
}

// GenerateTOTP computes the code for the given moment.
func GenerateTOTP(raw string, at time.Time) (TOTP, error) {
	secret, err := parseTOTP(raw)
	if err != nil {
		return TOTP{}, err
	}

	counter := make([]byte, 8)
	binary.BigEndian.PutUint64(counter, uint64(at.Unix()/int64(secret.period)))
	mac := hmac.New(secret.algo, secret.key)
	mac.Write(counter)
	sum := mac.Sum(nil)

	offset := sum[len(sum)-1] & 0x0f
	number := binary.BigEndian.Uint32(sum[offset:offset+4]) & 0x7fffffff
	modulus := uint32(1)
	for i := 0; i < secret.digits; i++ {
		modulus *= 10
	}
	code := strconv.FormatUint(uint64(number%modulus), 10)
	code = strings.Repeat("0", secret.digits-len(code)) + code

	return TOTP{Code: code, Period: secret.period, Remaining: secret.period - int(at.Unix()%int64(secret.period))}, nil
}
