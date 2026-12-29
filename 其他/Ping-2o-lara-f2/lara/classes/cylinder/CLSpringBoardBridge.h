//
//  CLSpringBoardBridge.h
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  RemoteCall/SpringBoard-runtime bridge built on lara's existing RemoteCall
//  primitive and the Cyanide-port CHRemote helpers (no exploit, offsets or
//  code injection). Probes Cylinder's SpringBoard hook points and can install
//  the one hook expressible with existing IMP substitution
//  (-[SBFolderView iconVisibilityHandling] -> NO via -[NSObject isProxy]).
//  Full per-frame Lua animation still requires in-SpringBoard code injection;
//  see PORT_NOTES.md.
//

#ifndef CLSPRINGBOARDBRIDGE_H
#define CLSPRINGBOARDBRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Writes a JSON array of {class, selector, classFound, methodFound, imp}
/// for Cylinder's hook points into out. Requires ch_remote_set_session() first.
/// Returns 0 on success, -1 when no SpringBoard RemoteCall session is bound.
int cl_sb_probe_hooks_json(char *out, int cap);

/// Installs/restores the SBFolderView.iconVisibilityHandling -> NO hook using
/// method_setImplementation to NSObject.isProxy's IMP. Journaled per
/// SpringBoard pid/boot. Returns 1 on success, 0 failure, 2 already/not needed.
int cl_sb_visibility_install(char *msg, int cap);
int cl_sb_visibility_restore(char *msg, int cap);
int cl_sb_visibility_installed(void);

#ifdef __cplusplus
}
#endif

#endif /* CLSPRINGBOARDBRIDGE_H */
