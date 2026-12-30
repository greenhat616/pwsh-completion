# GNU Make entry points. Build.ps1 is shared with CI and works without Make.
PWSH ?= pwsh
RUN := "$(PWSH)" -NoLogo -NoProfile -NonInteractive -File ./Build.ps1
.DEFAULT_GOAL := all

.PHONY: all fmt vet test check build install
all check test vet build install:
	$(RUN) -Task $@

fmt:
	$(RUN) -Task Format
