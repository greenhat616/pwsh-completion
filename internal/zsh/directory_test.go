package zsh

import (
	"encoding/hex"
	"strings"
	"testing"
)

func TestDirectoryFrame(t *testing.T) {
	for _, invalid := range []string{"", ".", "C:foo", "/home", `\\server\share`, `9:\tmp`, "C:\\\n", "C:\\\x00"} {
		if _, err := directoryFrame(invalid); err != ErrDirectory {
			t.Errorf("accepted %q", invalid)
		}
	}
	frame, err := directoryFrame(`C:\测试\work (x) $`)
	if err != nil || !strings.HasPrefix(frame, "DIR\t") {
		t.Fatal(frame, err)
	}
	raw, err := hex.DecodeString(strings.ReplaceAll(frame[4:], `\x`, ""))
	if err != nil || string(raw) != "/cygdrive/c/测试/work (x) $" {
		t.Fatal(string(raw), err)
	}
}
