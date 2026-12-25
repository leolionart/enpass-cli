package enpass

import (
	"bufio"
	"crypto/sha512"
	"os"

	"github.com/pkg/errors"
	"golang.org/x/crypto/argon2"
	"golang.org/x/crypto/pbkdf2"
)

const (
	// current key derivation algo
	keyDerivationAlgo = "pbkdf2"
	// announced replacement for PBKDF2, with its published default parameters
	argon2idAlgo       = "argon2id"
	argon2idIterations = 10
	argon2idMemoryKiB  = 32 * 1024
	argon2idLanes      = 4
	// current database encryption algo
	dbEncryptionAlgo = "aes-256-cbc"
	// database key salt length
	saltLength = 16
	// length of the database master key (capped)
	masterKeyLength = 64
)

// generateMasterPassword : generates the master password to decrypt the vault database
func (v *Vault) generateMasterPassword(password []byte, keyfilePath string) ([]byte, error) {
	if keyfilePath == "" {
		v.logger.Debug("not using keyfile")

		if password == nil {
			return nil, errors.New("empty master password provided")
		}

		return password, nil
	}

	v.logger.Debug("using keyfile")

	keyfileBytes, err := loadKeyFilePassword(keyfilePath)
	if err != nil {
		return nil, err
	}

	return append(password, keyfileBytes...), nil
}

// extractSalt : extract the encryption salt stored in the database
func (v *Vault) extractSalt() ([]byte, error) {
	f, err := os.OpenFile(v.databaseFilename, os.O_RDONLY, 0)
	if err != nil {
		return []byte{}, errors.Wrap(err, "could not open database")
	}
	defer func() { _ = f.Close() }()

	bytesSalt, err := bufio.NewReader(f).Peek(saltLength)
	if err != nil {
		return []byte{}, errors.Wrap(err, "could not read database salt")
	}

	return bytesSalt, nil
}

// deriveKeyCandidates : generate the possible SQLCipher crypto keys, possibly with the 64-bit Keyfile.
// PBKDF2 yields exactly one key. Argon2id support is experimental, see below.
func (v *Vault) deriveKeyCandidates(masterPassword []byte, salt []byte) ([][]byte, error) {
	if v.vaultInfo.EncryptionAlgo != dbEncryptionAlgo {
		return nil, errors.New("database encryption algo has changed, open up a github issue")
	}

	switch v.vaultInfo.KDFAlgo {
	case keyDerivationAlgo:
		// The database key is derived from the master password
		// and the database salt with PBKDF2-HMAC-SHA512
		return [][]byte{pbkdf2.Key(masterPassword, salt, v.vaultInfo.KDFIterations, sha512.Size, sha512.New)}, nil
	case argon2idAlgo:
		// EXPERIMENTAL: Enpass has announced the parameters but not the vault
		// layout, and this has not been verified against a real Argon2id vault.
		// A wrong guess only fails to open the database.
		iterations := uint32(argon2idIterations)
		if i := v.vaultInfo.KDFIterations; i >= 2 && i <= 100 {
			iterations = uint32(i)
		}
		candidates := [][]byte{}
		for _, length := range []uint32{sha512.Size, sha512.Size256} {
			candidates = append(candidates, argon2.IDKey(masterPassword, salt, iterations, argon2idMemoryKiB, argon2idLanes, length))
		}
		return candidates, nil
	default:
		return nil, errors.New("unsupported key derivation algo: " + v.vaultInfo.KDFAlgo)
	}
}
