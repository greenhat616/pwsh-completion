//go:build windows && amd64

package carapace

import "testing"

func TestPayload(t *testing.T) {
	for _, s := range []string{`{}`, `{"isError":true}`, `{"content":[{"text":"{}"}]}`} {
		if _, err := payload([]byte(s)); err == nil {
			t.Fatal(s)
		}
	}
	data, err := payload([]byte(`{"content":[{"text":"{\"version\":\"v1\",\"values\":[]}"}]}`))
	if err != nil || string(data) != `{"version":"v1","values":[]}` {
		t.Fatal(string(data), err)
	}
}
