package zsh

import (
	"errors"
	"strings"
)

var ErrDirectory = errors.New("unsupported or inaccessible working directory")

// Send a literal path as printable hex to a dedicated ZLE widget, never as
// shell input. Avoid stale directory reuse when a path is not accessible.
func directoryFrame(cwd string) (string, error) {
	if len(cwd) < 3 || cwd[1:3] != `:\` || len(cwd) > 2048 || strings.ContainsAny(cwd, "\r\n\x00") {
		return "", ErrDirectory
	}
	drive := strings.ToLower(cwd[:1])
	if drive < "a" || drive > "z" {
		return "", ErrDirectory
	}
	path := "/cygdrive/" + drive + strings.ReplaceAll(cwd[2:], `\`, "/")
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteString("DIR\t")
	for _, v := range []byte(path) {
		b.WriteString(`\x`)
		b.WriteByte(hex[v>>4])
		b.WriteByte(hex[v&15])
	}
	return b.String(), nil
}
