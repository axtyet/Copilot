package daemon

import (
	"context"
	"os"
	"path/filepath"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/update"
	"github.com/chenhg5/linker/internal/version"
)

// releasesPage is where older releases are, when none is kept.
const releasesPage = "https://github.com/chenhg5/linker/releases"

// previousView is UpdateInfo.Previous: the kept copy, if any.
func (s *Service) previousView() *api.UpdatePrevious {
	if s.home == "" || s.mobile() {
		return nil
	}
	p, err := s.keptPrevious()
	if err != nil {
		return nil
	}
	v := &api.UpdatePrevious{Version: p.Version, At: p.At, Until: p.At.Add(keepPrevious), CanRollback: s.installUpdate != nil}
	if s.shared != nil {
		// Kept for the computer until the next update; going back asks an
		// administrator.
		v.Until, v.CanRollback, v.NeedsAdmin = time.Time{}, true, true
	}
	return v
}

// keptPrevious is the note on the kept copy, when the copy is there.
func (s *Service) keptPrevious() (previousInfo, error) {
	if s.shared != nil {
		return s.sharedPrevious()
	}
	p, err := readPrevious(s.previousPath())
	if err != nil {
		return p, err
	}
	if p.File == "" || p.Version == version.Version || onlyEntry(update.PreviousDir(s.updatesDir())) != p.File {
		return p, os.ErrNotExist
	}
	return p, nil
}

// forgetPrevious removes the kept copy and its note.
func (s *Service) forgetPrevious() {
	os.Remove(s.previousPath())
	os.RemoveAll(update.PreviousDir(s.updatesDir()))
}

// RollbackUpdate goes back to the version the last update replaced (or,
// with Forget, removes the copy kept of it). It installs the kept copy as
// an update would: the app checks it, quits, swaps itself and starts the
// older version, and keeps this one in turn, so going back can itself be
// undone. When the profile changed since the update, the person chooses
// to keep it or to restore the backup saved just before the update. The
// newer release is then dismissed, so Linker does not remind of it again.
func (s *Service) RollbackUpdate(ctx context.Context, req api.UpdateRollback) (api.UpdateRollbackResult, error) {
	s.rollingBack.Lock()
	defer s.rollingBack.Unlock()
	if s.home == "" || s.mobile() {
		return api.UpdateRollbackResult{}, errorf(api.CodeUnsupported, "install an older version from "+releasesPage, "this Linker keeps no previous version")
	}
	switch req.Profile {
	case "", api.RollbackProfileKeep, api.RollbackProfileRestore:
	default:
		return api.UpdateRollbackResult{}, errorf(api.CodeBadRequest, "use keep or restore", "unknown profile choice %q", req.Profile)
	}
	p, err := s.keptPrevious()
	if err != nil {
		return api.UpdateRollbackResult{}, errorf(api.CodeNotFound, "install an older version from "+releasesPage, "no previous version is kept")
	}
	res := api.UpdateRollbackResult{DryRun: req.DryRun, Version: p.Version, From: version.Version, Backup: p.Backup}
	kept := filepath.Join(update.PreviousDir(s.updatesDir()), p.File)
	if req.Forget {
		if !req.DryRun {
			if s.shared != nil {
				if err := s.shared.ForgetPrevious(); err != nil {
					return res, adminError(err, "try again", "remove the kept copy: %v", err)
				}
				os.Remove(s.previousPath())
			} else {
				s.forgetPrevious()
			}
			s.event("update", "the copy of Linker %s kept for going back was removed", p.Version)
		}
		res.Forgotten = true
		return res, nil
	}
	if s.shared != nil {
		// The elevated step checks the kept copy against its own note.
	} else if s.installUpdate == nil {
		return res, errorf(api.CodeUnsupported, "install "+p.Version+" from "+releasesPage, "this Linker cannot install versions itself")
	}
	if s.shared != nil {
		// Checked by the elevated step.
	} else if sum, err := update.FileSum(kept); err != nil || sum != p.SHA256 {
		if !req.DryRun {
			s.forgetPrevious()
			s.event("update", "the copy of Linker %s kept for going back was damaged and was removed", p.Version)
		}
		return res, errorf(api.CodeNotFound, "install "+p.Version+" from "+releasesPage, "the kept copy of %s does not match its checksum", p.Version)
	}

	// The profile: unchanged since the update, or the person's choice.
	previewID := ""
	if p.Backup != "" {
		if pv, err := s.PreviewRestoreContext(ctx, api.RestorePreviewRequest{BackupID: p.Backup}); err == nil && len(pv.Changes) > 0 {
			res.ProfileChanged, res.Changes, previewID = true, pv.Changes, pv.PreviewID
		}
	}
	switch {
	case !res.ProfileChanged:
		res.Profile = api.RollbackProfileUnchanged
	case req.Profile != "":
		res.Profile = req.Profile
	case !req.DryRun:
		return res, errorf(api.CodeBadRequest, "choose keep (the older version may drop settings it does not know) or restore (the profile from before the update)", "the profile changed since the update to %s", version.Version)
	}
	if req.DryRun {
		return res, nil
	}
	if res.Profile == api.RollbackProfileRestore {
		if _, err := s.RestoreBackup(api.RestoreRequest{PreviewID: previewID}); err != nil {
			return res, err
		}
	}

	if s.shared != nil {
		return s.sharedRollback(res, p)
	}
	taken, err := update.TakePrevious(s.updatesDir(), p.File)
	if err != nil {
		return res, errorf(api.CodeInternal, "install "+p.Version+" from "+releasesPage, "the kept copy could not be moved: %v", err)
	}
	s.beforeInstall(p.Version, "before going back to "+p.Version)
	s.handOffToHelper()
	s.event("update", "going back to %s; Linker restarts", p.Version)
	if err := s.installUpdate(taken); err != nil {
		os.Remove(s.pendingPath())
		if update.PutBack(s.updatesDir(), taken, p.File) != nil {
			s.forgetPrevious()
		}
		s.mu.Lock()
		s.st.HelperCore = false // still here: nothing to take over
		s.saveState()
		s.mu.Unlock()
		return res, errorf(api.CodeInternal, "install "+p.Version+" from "+releasesPage, "install: %v", err)
	}
	// The note now describes this version, which the older one keeps (the
	// pending note becomes it when that one starts). Not reminded of this
	// release again; a later one reminds.
	os.Remove(s.previousPath())
	s.mu.Lock()
	s.st.UpdateDismissed = version.Version
	s.saveState()
	s.mu.Unlock()
	return res, nil
}

// sharedRollback goes back for a shared install: the elevated step puts
// the computer's kept copy back, and Linker restarts.
func (s *Service) sharedRollback(res api.UpdateRollbackResult, p previousInfo) (api.UpdateRollbackResult, error) {
	s.beforeInstall(p.Version, "before going back to "+p.Version)
	s.handOffToHelper()
	s.event("update", "going back to %s; Linker restarts", p.Version)
	if err := s.shared.Rollback(); err != nil {
		os.Remove(s.pendingPath())
		s.mu.Lock()
		s.st.HelperCore = false // still here: nothing to take over
		s.saveState()
		s.mu.Unlock()
		return res, adminError(err, "install "+p.Version+" from "+releasesPage, "go back: %v", err)
	}
	os.Remove(s.previousPath())
	s.mu.Lock()
	s.st.UpdateDismissed = version.Version
	s.saveState()
	s.mu.Unlock()
	return res, nil
}
