//
//  CLLuaView.h
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Lua view/layer metatable and BASE_TRANSFORM helper, ported from
//  Cylinder's lua_UIView.m against CLPageModel instead of live SpringBoard views.
//

#ifndef CLLUAVIEW_H
#define CLLUAVIEW_H

#import "CLPageModel.h"
#include "lua_embed/lua.h"
#include "lua_embed/lauxlib.h"

void cl_create_uiview_metatable(lua_State *L);
int cl_push_base_transform(lua_State *L);

#endif /* CLLUAVIEW_H */
