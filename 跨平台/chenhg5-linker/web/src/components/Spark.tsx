// Spark draws the last 60 seconds of traffic.
// Download is filled, upload is a dashed line.
export function Spark({ history, height = 44, id = "spark" }: { history: { up: number; down: number }[]; height?: number; id?: string }) {
  const W = 240;
  const H = height;
  const pts = Array.from({ length: 60 }, (_, i) => history[history.length - 60 + i] ?? { up: 0, down: 0 });
  const max = Math.max(1024, ...pts.map((p) => Math.max(p.up, p.down)));
  const xy = (v: number, i: number) => `${((i / 59) * W).toFixed(1)},${(H - (v / max) * (H - 2) - 1).toFixed(1)}`;
  const down = pts.map((p, i) => xy(p.down, i)).join(" ");
  const up = pts.map((p, i) => xy(p.up, i)).join(" ");
  return (
    <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="none" className="w-full" style={{ height }} aria-hidden>
      <defs>
        <linearGradient id={id} x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stopColor="rgb(var(--accent))" stopOpacity="0.28" />
          <stop offset="1" stopColor="rgb(var(--accent))" stopOpacity="0" />
        </linearGradient>
      </defs>
      <polygon points={`0,${H} ${down} ${W},${H}`} fill={`url(#${id})`} />
      <polyline points={down} fill="none" stroke="rgb(var(--accent))" strokeWidth="1.5" vectorEffect="non-scaling-stroke" />
      <polyline points={up} fill="none" stroke="rgb(var(--accent2))" strokeWidth="1.2" strokeDasharray="3 3" vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

