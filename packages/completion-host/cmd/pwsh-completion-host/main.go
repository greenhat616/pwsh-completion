//go:build windows && amd64

// Command pwsh-completion-host serves private or shared PowerShell completion sessions.
package main

import (
	"fmt"
	"io"
	"os"

	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/host"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/shared"
	"github.com/greenhat616/pwsh-completion/packages/completion-host/internal/zsh"
)

func run(args []string, in io.Reader, out io.Writer) error {
	if len(args) == 4 && args[0] == "--serve" {
		return shared.Run(args[1], args[2], args[3])
	}
	if len(args) != 1 {
		return fmt.Errorf("usage: pwsh-completion-host.exe [--serve KEY] <absolute-path-to-zsh.exe> [carapace.exe]")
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
