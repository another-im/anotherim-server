package main

import (
	"log/slog"

	"golang.org/x/sys/unix"
)

// harden keeps passwords under way out of core dumps, which are files, and
// away from other processes of the same user.
func harden(log *slog.Logger) {
	if err := unix.Prctl(unix.PR_SET_DUMPABLE, 0, 0, 0, 0); err != nil {
		log.Warn("PR_SET_DUMPABLE failed", "err", err)
	}
	if err := unix.Setrlimit(unix.RLIMIT_CORE, &unix.Rlimit{}); err != nil {
		log.Warn("RLIMIT_CORE failed", "err", err)
	}
}
