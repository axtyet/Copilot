//
//  CylinderLua.h
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Flat C API for the embedded Lua 5.5 runtime + synthetic page model.
//  Swift files in lara/views/tweaks/cylinder/ bind to these symbols with
//  @_silgen_name (no bridging-header edit required).
//

#ifndef CYLINDERLUA_H
#define CYLINDERLUA_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void CLCylinderEngine;

/// Creates a Lua state and loads each script path (absolute paths, with
/// Cylinder's sandboxed environment: no io/package, dofile relative to the
/// script's folder). Returns NULL only on allocation/state failure.
CLCylinderEngine *cl_engine_create(const char *const *paths, int count, int randomize);
void cl_engine_destroy(CLCylinderEngine *engine);

/// Number of scripts still alive (failed scripts are removed like Cylinder).
int cl_engine_loaded_count(CLCylinderEngine *engine);

/// Runs one frame over a synthetic page of the given geometry. Returns 1 if at
/// least one script remains loaded, 0 if none remain or none were loaded.
int cl_engine_run_frame(CLCylinderEngine *engine,
                        double pageWidth, double pageHeight,
                        int cols, int rows, int iconCount,
                        double offset, double screenW, double screenH,
                        unsigned int seed);

/// Output entries after the last frame: index 0 is the page, 1..iconCount icons.
int cl_engine_entry_count(CLCylinderEngine *engine);
/// Fills 16 transform doubles + position/frame/alpha/row/col/isPage. Returns 1 ok.
int cl_engine_entry_info(CLCylinderEngine *engine, int index,
                         double *outTransform16,
                         double *outPosX, double *outPosY,
                         double *outFrameX, double *outFrameY,
                         double *outFrameW, double *outFrameH,
                         double *outAlpha,
                         int *outRow, int *outCol, int *outIsPage);
/// Packed variant for Swift: out[26] = transform[16], posX, posY,
/// frameX, frameY, frameW, frameH, alpha, row, col, isPage.
int cl_engine_entry_snapshot(CLCylinderEngine *engine, int index, double *out26);

const char *cl_engine_last_error(CLCylinderEngine *engine);
const char *cl_engine_error_log(CLCylinderEngine *engine);
const char *cl_engine_print_log(CLCylinderEngine *engine);
void cl_engine_clear_logs(CLCylinderEngine *engine);

/// Compiles and runs one script for one synthetic frame. Returns 0 on success;
/// non-zero on load/runtime error (message copied to errBuf).
int cl_engine_validate_script(const char *path, char *errBuf, int errCap);

#ifdef __cplusplus
}
#endif

#endif /* CYLINDERLUA_H */
