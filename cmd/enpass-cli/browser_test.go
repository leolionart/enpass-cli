package main

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func framed(message string) *bytes.Buffer {
	var b bytes.Buffer
	_ = binary.Write(&b, binary.LittleEndian, uint32(len(message)))
	b.WriteString(message)
	return &b
}

func TestBrowserHostRelays(t *testing.T) {
	// a unix socket path must be short, which t.TempDir is not
	dir, err := os.MkdirTemp("/tmp", "eb")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	got := make(chan string, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		line, _ := bufio.NewReader(conn).ReadString('\n')
		got <- line
		_, _ = conn.Write([]byte("{\"ok\":true}\n"))
	}()
	var out bytes.Buffer
	if err := runBrowserHost(framed("{\"action\":\n\"list\"}"), &out, socket, nil); err != nil {
		t.Fatal(err)
	}
	if line := <-got; line != "{\"action\":\"list\"}\n" {
		t.Fatalf("sent %q", line)
	}
	if !strings.Contains(out.String()[4:], `"ok":true`) || binary.LittleEndian.Uint32(out.Bytes()) != uint32(out.Len()-4) {
		t.Fatalf("answered %q", out.String())
	}
}

func TestBrowserHostWithoutTheApp(t *testing.T) {
	launched := 0
	launch := func() error { launched++; return nil }
	var out bytes.Buffer
	missing := filepath.Join(t.TempDir(), "none")
	if err := runBrowserHost(framed(`{"action":"list"}`), &out, missing, launch); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "not_running") || launched != 0 {
		t.Fatalf("answered %q, launched %d", out.String(), launched)
	}
	_ = runBrowserHost(framed(`{"action":"open"}`), &out, missing, launch)
	if launched != 1 {
		t.Fatal("open must start the app")
	}
	huge := make([]byte, 4)
	binary.LittleEndian.PutUint32(huge, maxBrowserMessage+1)
	if err := runBrowserHost(bytes.NewReader(huge), &out, missing, launch); err == nil {
		t.Fatal("accepted a huge message")
	}
}
