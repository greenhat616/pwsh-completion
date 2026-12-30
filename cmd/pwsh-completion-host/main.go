//go:build windows && amd64

// Command pwsh-completion-host serves a single PowerShell completion session.
package main

import (
	"fmt"
	"io"
	"os"

	"github.com/greenhat616/pwsh-completion-host/internal/host"
	"github.com/greenhat616/pwsh-completion-host/internal/zsh"
)

func run(args []string, in io.Reader, out io.Writer) error {
	if len(args) != 1 {
		return fmt.Errorf("usage: pwsh-completion-host.exe <absolute-path-to-zsh.exe>")
	}
	session, err := zsh.Start(args[0])
	if err != nil {
		return fmt.Errorf("start Zsh: %w", err)
	}
	if err := host.Serve(in, out, session.Complete); err != nil {
		_ = session.Close()
		return err
	}
	return session.Close()
}

func main() {
	if err := run(os.Args[1:], os.Stdin, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
