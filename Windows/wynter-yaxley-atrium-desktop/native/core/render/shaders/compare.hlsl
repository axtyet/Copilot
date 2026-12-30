// A single changed RGB texel invalidates the glass. Both inputs have the same
// BGRA8 format and extent, so Load returns matching zeros past the last tile.
Texture2D<float4> Cur : register(t0);
Texture2D<float4> Prev : register(t1);
RWStructuredBuffer<uint> Out : register(u0);
groupshared uint Changed;

// An 8x8 group covers a 32x32 tile. Neighbouring lanes read neighbouring
// pixels. Stop each lane at its first difference and publish once per tile.
[numthreads(8, 8, 1)] void CS(uint3 group : SV_GroupID, uint3 local : SV_GroupThreadID, uint lane : SV_GroupIndex) {
    if (lane == 0)
        Changed = 0;
    GroupMemoryBarrierWithGroupSync();

    bool changed = false;
    [loop] for (uint y = 0; !changed && y < 4; ++y)
    {
        [loop] for (uint x = 0; !changed && x < 4; ++x)
        {
            int3 at = int3(group.xy * 32 + local.xy + uint2(x, y) * 8, 0);
            changed = any(Cur.Load(at).rgb != Prev.Load(at).rgb);
        }
    }
    if (changed)
        InterlockedOr(Changed, 1);
    GroupMemoryBarrierWithGroupSync();
    if (lane == 0 && Changed != 0)
        InterlockedOr(Out[0], 1);
}
