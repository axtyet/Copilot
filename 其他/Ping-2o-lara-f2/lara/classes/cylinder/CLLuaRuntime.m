//
//  CLLuaRuntime.m
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Port of Cylinder's luastuff.m onto the embedded Lua 5.5.1 runtime and the
//  CLPageModel synthetic page. Keeps Cylinder's sandbox (no io/package
//  libraries, dangerous os functions removed), relative dofile/loadfile
//  environment, print/popup capture, per-frame script execution and the
//  "remove a failing script" behaviour.
//

#import "CylinderLua.h"
#import "CLPageModel.h"
#import "CLLuaView.h"

#import <Foundation/Foundation.h>
#import <limits.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#include "lua_embed/lua.h"
#include "lua_embed/lauxlib.h"
#include "lua_embed/lualib.h"

#define CL_MAX_LOG_CHARS (192 * 1024)

@class CLLuaEngine;

@interface CLLuaEngine : NSObject {
@public
    lua_State *L;
    int *_scripts;
    NSUInteger _scriptCount;
    NSMutableArray<NSString *> *_scriptNames;
    BOOL _randomize;
    CLPageContext *_context;
    double _geomW;
    double _geomH;
    int _geomCols;
    int _geomRows;
    int _geomIcons;
    double _screenW;
    double _screenH;
    NSMutableString *_errorLog;
    NSMutableString *_printLog;
    NSMutableString *_lastError;
}
@end

static const char *const CL_OS_DANGER[] = {
    "exit", "setlocale", "remove", "tmpname", "rename", "execute", NULL
};

static void cl_append_capped(NSMutableString *dst, NSString *text)
{
    if (!dst || !text.length) return;
    if (dst.length + text.length + 1 > CL_MAX_LOG_CHARS) {
        if (dst.length > CL_MAX_LOG_CHARS / 2) {
            [dst deleteCharactersInRange:NSMakeRange(0, dst.length - CL_MAX_LOG_CHARS / 2)];
        }
    }
    [dst appendString:text];
    if (![text hasSuffix:@"\n"]) [dst appendString:@"\n"];
}

static CLLuaEngine *cl_engine_from_lua(lua_State *L)
{
    lua_getfield(L, LUA_REGISTRYINDEX, "cl_engine");
    void *ptr = lua_touserdata(L, -1);
    lua_pop(L, 1);
    return (__bridge CLLuaEngine *)ptr;
}

static void cl_record_error_lua(CLLuaEngine *engine, NSString *message)
{
    if (!engine || !message) return;
    engine->_lastError = [message mutableCopy];
    cl_append_capped(engine->_errorLog, message);
}

static int cl_loadfile_override(lua_State *L)
{
    const char *file = lua_tostring(L, 1);
    const char *subfolder = lua_tostring(L, lua_upvalueindex(2));

    char buffer[PATH_MAX];
    if (file != NULL && subfolder != NULL) {
        snprintf(buffer, sizeof(buffer), "%s/%s", subfolder, file);
        file = buffer;
    }

    int top = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);

    if (file != NULL) {
        lua_pushstring(L, file);
        lua_remove(L, 2);
        lua_insert(L, 2);
    }
    const int success = lua_pcall(L, top, 1, 0);
    if (success != LUA_OK) {
        return luaL_error(L, "%s", lua_tostring(L, -1));
    }
    return 1;
}

static void cl_changedofile(lua_State *L, const char *folder, const char *func)
{
    lua_getupvalue(L, -2, 1);          // _ENV of the loaded chunk
    lua_pushstring(L, func);
    lua_gettable(L, -2);               // original dofile/loadfile
    lua_pushstring(L, folder);
    lua_pushcclosure(L, cl_loadfile_override, 2);
    lua_pushstring(L, func);
    lua_pushvalue(L, -2);
    lua_settable(L, -5);               // new env[func] = override
    lua_pop(L, 2);
}

static void cl_set_environment(lua_State *L, const char *script)
{
    char folderbuf[PATH_MAX];
    snprintf(folderbuf, sizeof(folderbuf), "%s", script ? script : "");
    char *slash = strrchr(folderbuf, '/');
    if (slash) *slash = '\0';
    else folderbuf[0] = '\0';
    const char *folder = folderbuf;

    lua_newtable(L);                   // new env
    lua_newtable(L);                   // metatable
    lua_pushstring(L, "__index");
    lua_getupvalue(L, -4, 1);          // original _ENV
    lua_settable(L, -3);               // mt.__index = _ENV
    lua_setmetatable(L, -2);           // setmetatable(newenv, mt)
    cl_changedofile(L, folder, "dofile");
    cl_changedofile(L, folder, "loadfile");
    lua_setupvalue(L, -2, 1);          // chunk's _ENV = newenv
}

static int cl_concat_args(lua_State *L, const char *func_name, const char *separator)
{
    const int n = lua_gettop(L);
    int i;
    NSMutableString *result = [NSMutableString string];
    lua_getglobal(L, "tostring");
    for (i = 1; i <= n; i++) {
        const char *s;
        lua_pushvalue(L, -1);
        lua_pushvalue(L, i);
        lua_call(L, 1, 1);
        s = lua_tolstring(L, -1, NULL);
        if (s == NULL) {
            return luaL_error(L, "'tostring' must return a string to '%s'", func_name);
        }
        if (i > 1) [result appendFormat:@"%s", separator];
        [result appendFormat:@"%s", s];
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    lua_pushstring(L, result.UTF8String);
    return 1;
}

static int cl_lua_print(lua_State *L)
{
    cl_concat_args(L, "print", "\t");
    CLLuaEngine *engine = cl_engine_from_lua(L);
    if (engine) {
        NSString *msg = [NSString stringWithUTF8String:lua_tostring(L, -1) ?: ""];
        cl_append_capped(engine->_printLog, msg);
    }
    return 0;
}

static int cl_lua_popup(lua_State *L)
{
    cl_concat_args(L, "popup", "\n");
    CLLuaEngine *engine = cl_engine_from_lua(L);
    if (engine) {
        NSString *msg = [NSString stringWithUTF8String:lua_tostring(L, -1) ?: ""];
        cl_append_capped(engine->_printLog, [NSString stringWithFormat:@"POPUP: %@", msg]);
    }
    return 0;
}

static int cl_subviewsaux(lua_State *L)
{
    const lua_Integer i = luaL_checkinteger(L, 2) + 1;
    lua_pushinteger(L, i);
    lua_pushvalue(L, -1);
    lua_gettable(L, 1);
    return (lua_isnil(L, -1)) ? 1 : 2;
}

static int cl_page_subviewsaux(lua_State *L)
{
    CLHandle *handle = (CLHandle *)lua_touserdata(L, 1);
    const lua_Integer i = luaL_checkinteger(L, 2);
    if (!handle || !handle->entry) return 0;

    NSUInteger count = 0;
    CLEntry *icons = [handle->entry->context iconEntriesWithCount:&count];
    if (i < 0 || (NSUInteger)i >= count) {
        lua_pushnil(L);
        return 1;
    }
    lua_pushinteger(L, i + 1);
    lua_pushlightuserdata(L, &icons[i].viewHandle);
    return 2;
}

static BOOL cl_is_page_handle(lua_State *L, int index)
{
    if (lua_type(L, index) != LUA_TLIGHTUSERDATA) return NO;
    CLHandle *handle = (CLHandle *)lua_touserdata(L, index);
    if (!handle || !handle->entry) return NO;
    CLEntry *entry = handle->entry;
    return handle->kind == CLHandleKindView && entry == &entry->context->_page;
}

static int cl_lua_subviews(lua_State *L)
{
    lua_pushcfunction(L, cl_is_page_handle(L, 1) ? cl_page_subviewsaux : cl_subviewsaux);
    lua_pushvalue(L, 1);
    lua_pushinteger(L, 0);
    return 3;
}

@implementation CLLuaEngine

- (instancetype)init
{
    if ((self = [super init])) {
        _scripts = NULL;
        _scriptCount = 0;
        _scriptNames = [NSMutableArray array];
        _errorLog = [NSMutableString string];
        _printLog = [NSMutableString string];
        _lastError = [NSMutableString string];
        _screenW = 390.0;
        _screenH = 844.0;
    }
    return self;
}

- (void)dealloc
{
    [self closeLua];
    free(_scripts);
    _scripts = NULL;
}

- (void)closeLua
{
    if (L != NULL) {
        lua_close(L);
        L = NULL;
    }
    free(_scripts);
    _scripts = NULL;
    _scriptCount = 0;
    [_scriptNames removeAllObjects];
}

- (void)createState
{
    L = luaL_newstate();
    if (!L) return;

    lua_pushlightuserdata(L, (__bridge void *)self);
    lua_setfield(L, LUA_REGISTRYINDEX, "cl_engine");

    luaL_openselectedlibs(L, ~(LUA_IOLIBK | LUA_LOADLIBK), 0);

    lua_getglobal(L, LUA_OSLIBNAME);
    for (const char *const *name = CL_OS_DANGER; *name; name++) {
        lua_pushnil(L);
        lua_setfield(L, -2, *name);
    }
    lua_pop(L, 1);

    lua_gc(L, LUA_GCGEN);

    lua_pushcfunction(L, cl_lua_print);
    lua_setglobal(L, "print");

    cl_push_base_transform(L);
    lua_setglobal(L, "BASE_TRANSFORM");

    lua_pushcfunction(L, cl_lua_subviews);
    lua_setglobal(L, "subviews");

    lua_pushcfunction(L, cl_lua_popup);
    lua_setglobal(L, "popup");

    cl_create_uiview_metatable(L);

    CLUpdateScreenMetrics(CGSizeMake(_screenW, _screenH));
    lua_pushnumber(L, CLPerspectiveDistance);
    lua_setglobal(L, "PERSPECTIVE_DISTANCE");
}

- (int)openScript:(const char *)path
{
    if (!L || !path) return -1;
    BOOL loaded = luaL_loadfile(L, path) == 0;
    if (loaded) {
        cl_set_environment(L, path);
        loaded = lua_pcall(L, 0, 1, 0) == 0;
        if (loaded && lua_isfunction(L, -1)) {
            return luaL_ref(L, LUA_REGISTRYINDEX);
        } else if (!loaded) {
            cl_record_error_lua(self, [NSString stringWithFormat:@"error opening %s: %s", path, lua_tostring(L, -1) ?: "?"]);
        } else {
            cl_record_error_lua(self, [NSString stringWithFormat:@"error opening %s: result must be a function", path]);
        }
    } else {
        cl_record_error_lua(self, [NSString stringWithFormat:@"%s", lua_tostring(L, -1) ?: "load error"]);
    }
    lua_pop(L, 1);
    return -1;
}

- (void)removeScriptAtIndex:(NSUInteger)index
{
    if (!L || index >= _scriptCount) return;
    luaL_unref(L, LUA_REGISTRYINDEX, _scripts[index]);
    memmove(&_scripts[index], &_scripts[index + 1],
            (_scriptCount - index - 1) * sizeof(int));
    _scriptCount--;
    if (index < _scriptNames.count) [_scriptNames removeObjectAtIndex:index];
}

- (BOOL)runStepWithContext:(CLPageContext *)context offset:(double)offset funcIndex:(NSUInteger)funcIndex
{
    lua_rawgeti(L, LUA_REGISTRYINDEX, _scripts[funcIndex]);

    lua_pushlightuserdata(L, &context->_page.viewHandle);
    lua_pushnumber(L, offset);
    lua_pushnumber(L, _screenW);
    lua_pushnumber(L, _screenH);

    if (lua_pcall(L, 4, 0, 0) == LUA_OK) return YES;

    NSString *err = [NSString stringWithUTF8String:lua_tostring(L, -1) ?: "lua error"];
    lua_pop(L, 1);
    NSString *name = funcIndex < _scriptNames.count ? _scriptNames[funcIndex] : @"script";
    cl_record_error_lua(self, [NSString stringWithFormat:@"%s: %@", name.UTF8String, err]);
    [self removeScriptAtIndex:funcIndex];
    return NO;
}

- (void)updateContextWithWidth:(double)w height:(double)h
                         cols:(int)cols rows:(int)rows icons:(int)icons
{
    if (_context && _geomW == w && _geomH == h &&
        _geomCols == cols && _geomRows == rows && _geomIcons == icons) {
        return;
    }
    _geomW = w; _geomH = h;
    _geomCols = cols; _geomRows = rows; _geomIcons = icons;
    _context = [[CLPageContext alloc] initWithPageWidth:w height:h
                                               columns:(NSUInteger)MAX(cols, 1)
                                                  rows:(NSUInteger)MAX(rows, 1)
                                             iconCount:(NSUInteger)MAX(icons, 0)];
}

@end

static CLLuaEngine *cl_engine_obj(CLCylinderEngine *engine)
{
    return (__bridge CLLuaEngine *)engine;
}

CLCylinderEngine *cl_engine_create(const char *const *paths, int count, int randomize)
{
    CLLuaEngine *engine = [[CLLuaEngine alloc] init];
    engine->_randomize = randomize ? YES : NO;
    [engine createState];
    if (!engine->L) return NULL;

    if (count > 0 && paths) {
        engine->_scripts = calloc((size_t)count, sizeof(int));
        if (!engine->_scripts) return NULL;
        for (int i = 0; i < count; i++) {
            if (!paths[i]) continue;
            int func = [engine openScript:paths[i]];
            if (func != -1) {
                engine->_scripts[engine->_scriptCount++] = func;
                [engine->_scriptNames addObject:[NSString stringWithUTF8String:paths[i]]];
            }
        }
    }
    return (__bridge_retained CLCylinderEngine *)engine;
}

void cl_engine_destroy(CLCylinderEngine *engine)
{
    if (!engine) return;
    CLLuaEngine *obj = (__bridge_transfer CLLuaEngine *)engine;
    (void)obj;
}

int cl_engine_loaded_count(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    return e ? (int)e->_scriptCount : 0;
}

int cl_engine_run_frame(CLCylinderEngine *engine,
                        double pageWidth, double pageHeight,
                        int cols, int rows, int iconCount,
                        double offset, double screenW, double screenH,
                        unsigned int seed)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    if (!e || !e->L) return 0;

    e->_screenW = screenW > 1 ? screenW : 390.0;
    e->_screenH = screenH > 1 ? screenH : 844.0;
    CLUpdateScreenMetrics(CGSizeMake(e->_screenW, e->_screenH));
    lua_pushnumber(e->L, CLPerspectiveDistance);
    lua_setglobal(e->L, "PERSPECTIVE_DISTANCE");

    [e updateContextWithWidth:pageWidth height:pageHeight
                         cols:cols rows:rows icons:iconCount];
    CLPageContext *context = e->_context;
    if (!context) return 0;

    [context prepareForFrame];
    if (e->_scriptCount > 0) {
        if (e->_randomize) {
            while (e->_scriptCount > 0 &&
                   ![e runStepWithContext:context offset:offset funcIndex:(seed % e->_scriptCount)]) {
            }
        } else {
            for (NSUInteger i = 0; i < e->_scriptCount;) {
                if ([e runStepWithContext:context offset:offset funcIndex:i]) i++;
            }
        }
    }
    [context finishFrame];
    return e->_scriptCount > 0 ? 1 : 0;
}

int cl_engine_entry_count(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    if (!e || !e->_context) return 0;
    return (int)(1 + e->_context->_count);
}

int cl_engine_entry_info(CLCylinderEngine *engine, int index,
                         double *outTransform16,
                         double *outPosX, double *outPosY,
                         double *outFrameX, double *outFrameY,
                         double *outFrameW, double *outFrameH,
                         double *outAlpha,
                         int *outRow, int *outCol, int *outIsPage)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    if (!e || !e->_context) return 0;
    CLPageContext *ctx = e->_context;
    if (index < 0 || index > (int)ctx->_count) return 0;

    CLEntry *entry = index == 0 ? &ctx->_page : &ctx->_entries[index - 1];
    CATransform3D t = CLEntryCommittedTransform(entry);
    CGPoint p = CLEntryCommittedPosition(entry);
    CGFloat a = CLEntryCommittedAlpha(entry);
    CGRect f = CLEntryCommittedFrame(entry);

    if (outTransform16) {
        double *m = outTransform16;
        m[0] = t.m11; m[1] = t.m12; m[2] = t.m13; m[3] = t.m14;
        m[4] = t.m21; m[5] = t.m22; m[6] = t.m23; m[7] = t.m24;
        m[8] = t.m31; m[9] = t.m32; m[10] = t.m33; m[11] = t.m34;
        m[12] = t.m41; m[13] = t.m42; m[14] = t.m43; m[15] = t.m44;
    }
    if (outPosX) *outPosX = p.x;
    if (outPosY) *outPosY = p.y;
    if (outFrameX) *outFrameX = f.origin.x;
    if (outFrameY) *outFrameY = f.origin.y;
    if (outFrameW) *outFrameW = f.size.width;
    if (outFrameH) *outFrameH = f.size.height;
    if (outAlpha) *outAlpha = a;
    if (outRow) *outRow = (int)entry->row;
    if (outCol) *outCol = (int)entry->column;
    if (outIsPage) *outIsPage = entry->isPage ? 1 : 0;
    return 1;
}

int cl_engine_entry_snapshot(CLCylinderEngine *engine, int index, double *out26)
{
    if (!out26) return 0;
    int row = 0, col = 0, isPage = 0;
    double posX = 0, posY = 0, frameX = 0, frameY = 0, frameW = 0, frameH = 0, alpha = 1;
    if (!cl_engine_entry_info(engine, index, out26, &posX, &posY,
                              &frameX, &frameY, &frameW, &frameH, &alpha,
                              &row, &col, &isPage)) return 0;
    out26[16] = posX;
    out26[17] = posY;
    out26[18] = frameX;
    out26[19] = frameY;
    out26[20] = frameW;
    out26[21] = frameH;
    out26[22] = alpha;
    out26[23] = (double)row;
    out26[24] = (double)col;
    out26[25] = (double)isPage;
    return 1;
}

const char *cl_engine_last_error(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    return e ? e->_lastError.UTF8String : NULL;
}

const char *cl_engine_error_log(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    return e ? e->_errorLog.UTF8String : NULL;
}

const char *cl_engine_print_log(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    return e ? e->_printLog.UTF8String : NULL;
}

void cl_engine_clear_logs(CLCylinderEngine *engine)
{
    CLLuaEngine *e = cl_engine_obj(engine);
    if (!e) return;
    [e->_errorLog setString:@""];
    [e->_printLog setString:@""];
    [e->_lastError setString:@""];
}

int cl_engine_validate_script(const char *path, char *errBuf, int errCap)
{
    if (errBuf && errCap > 0) errBuf[0] = '\0';
    if (!path) return -1;
    const char *paths[1] = { path };
    CLCylinderEngine *engine = cl_engine_create(paths, 1, 0);
    if (!engine) {
        if (errBuf && errCap > 0) snprintf(errBuf, (size_t)errCap, "failed to create Lua state");
        return -1;
    }
    CLLuaEngine *e = cl_engine_obj(engine);
    int rc = 0;
    if (e->_scriptCount == 0) {
        rc = -1;
    } else {
        cl_engine_run_frame(engine, 390.0, 844.0, 4, 6, 24, 60.0, 390.0, 844.0, 1);
        if (e->_errorLog.length > 0) rc = -1;
    }
    if (rc != 0 && errBuf && errCap > 0) {
        NSString *msg = e->_lastError.length ? e->_lastError : @"script failed";
        snprintf(errBuf, (size_t)errCap, "%s", msg.UTF8String);
    }
    cl_engine_destroy(engine);
    return rc;
}
