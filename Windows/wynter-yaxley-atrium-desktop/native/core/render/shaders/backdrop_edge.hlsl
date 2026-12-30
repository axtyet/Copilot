// Only the off-monitor ROI strips are shaded. Rows also cover the corners.
cbuffer EdgeParams : register(b0)
{
    int2 Origin;
    int2 Extent;
};
Texture2D Rows : register(t0);
Texture2D Columns : register(t1);

float4 PS(float4 position : SV_Position) : SV_Target
{
    int2 p = int2(position.xy) + Origin;
    if (p.y < 0 || p.y >= Extent.y)
        return Rows.Load(int3(clamp(p.x, 0, Extent.x - 1), p.y < 0 ? 0 : 1, 0));
    return Columns.Load(int3(p.x < 0 ? 0 : 1, p.y, 0));
}
