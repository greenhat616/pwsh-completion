//go:build windows && amd64

package zsh

import (
	"syscall"
	"unsafe"
)

// Keep one non-inheritable job handle until process exit. Even an abrupt
// shutdown of the parent closes the last handle and kills the whole MSYS tree.
func ownProcessTree() error {
	kernel := syscall.NewLazyDLL("kernel32.dll")
	job, _, err := kernel.NewProc("CreateJobObjectW").Call(0, 0)
	if job == 0 {
		return err
	}
	const jobObjectExtendedLimitInformation = 9
	const killOnJobClose = 0x2000
	// JOBOBJECT_EXTENDED_LIMIT_INFORMATION on Windows x64 (144 bytes).
	type extendedLimit struct {
		UserTime, JobTime    int64
		Flags, Padding       uint32
		MinWS, MaxWS         uintptr
		ActiveProcesses, Pad uint32
		Affinity             uintptr
		Priority, Scheduling uint32
		Counters             [6]uint64
		Memory               [4]uintptr
	}
	limits := extendedLimit{Flags: killOnJobClose}
	ok, _, err := kernel.NewProc("SetInformationJobObject").Call(job, jobObjectExtendedLimitInformation, uintptr(unsafe.Pointer(&limits)), unsafe.Sizeof(limits))
	if ok == 0 {
		return err
	}
	self, err := syscall.GetCurrentProcess()
	if err != nil {
		return err
	}
	ok, _, err = kernel.NewProc("AssignProcessToJobObject").Call(job, uintptr(self))
	if ok == 0 {
		return err
	}
	return nil
}
