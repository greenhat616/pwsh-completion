package host

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestSharedDispatch(t *testing.T) {
	var out bytes.Buffer
	input := strings.NewReader(`{"id":1,"args":["tool","a b"],"cwd":"C:\\one","provider":"carapace","bridge":"cobra"}
{"id":2,"args":["tool","foo"],"cwd":"D:\\two"}
`)
	mcp := func(cwd string, args []string, bridge string) (json.RawMessage, int, error) {
		if cwd != `C:\one` || args[1] != "a b" || bridge != "cobra" {
			t.Fatal(cwd, args, bridge)
		}
		return json.RawMessage(`{"version":"v1","values":[]}`), 123, nil
	}
	zle := func(cwd, line, prefix string) (Result, error) {
		if cwd != `D:\two` || line != "tool foo" || prefix != "foo" {
			t.Fatal(cwd, line, prefix)
		}
		return Result{ZLEMicros: 9}, nil
	}
	if err := ServeEngine(input, &out, Dynamic(mcp, zle)); err != nil {
		t.Fatal(err)
	}
	dec := json.NewDecoder(&out)
	var first, second reply
	if dec.Decode(&first) != nil || dec.Decode(&second) != nil || first.WorkerPID != 123 || first.ID != 1 || second.ID != 2 || second.ZLEMicros != 9 || second.Payload != nil {
		t.Fatal(first, second)
	}
}
