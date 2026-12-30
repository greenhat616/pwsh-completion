//go:build windows && amd64

package shared

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"testing"
	"time"

	"github.com/Microsoft/go-winio"
)

func TestPipeLease(t *testing.T) {
	if _, err := listen("bad-key"); err == nil {
		t.Fatal("accepted malformed key")
	}
	key := fmt.Sprintf("%064X", time.Now().UnixNano())
	listener, err := listen(key)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	if other, err := listen(key); err == nil {
		other.Close()
		t.Fatal("second server acquired the same key")
	}
	s := service{ready: make(chan struct{})}
	close(s.ready)
	done := make(chan error, 2)
	var clients []net.Conn
	for range 2 {
		go func() {
			c, err := listener.Accept()
			if err == nil {
				s.clientCount.Add(1)
				s.handle(c)
			}
			done <- err
		}()
		timeout := 3 * time.Second
		client, err := winio.DialPipe(`\\.\pipe\pwsh-completion-v2-`+key, &timeout)
		if err != nil {
			t.Fatal(err)
		}
		defer client.Close()
		clients = append(clients, client)
		client.SetDeadline(time.Now().Add(timeout))
		var hello struct{ PID, Protocol int }
		if err := json.NewDecoder(client).Decode(&hello); err != nil || hello.PID != os.Getpid() || hello.Protocol != 2 {
			t.Fatalf("hello: %+v, %v", hello, err)
		}
	}
	for i, client := range clients {
		client.Close()
		select {
		case err := <-done:
			if err != nil || int(s.clientCount.Load()) != 1-i {
				t.Fatalf("lease %d: %v", i, err)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("lease did not close")
		}
	}
}
