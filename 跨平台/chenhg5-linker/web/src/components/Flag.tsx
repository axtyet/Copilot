import { Globe } from "lucide-react";

// Flags are bundled as images: emoji flags depend on the system font, and
// macOS hides some of them (🇹🇼 on systems set to mainland China), which
// shows as a crossed box. Very large SVGs (Serbia, Mexico, Spain, Croatia)
// are left to the emoji.
const files = import.meta.glob(
  "../../node_modules/flag-icons/flags/4x3/{us,jp,hk,tw,sg,kr,gb,de,fr,nl,ca,au,in,tr,ru,ar,br,cl,it,pt,ch,se,no,fi,dk,pl,ie,at,be,cz,hu,ro,ua,il,ae,sa,th,vn,my,id,ph,mo,kz,za,ng,eg,nz,is,lu,bg,gr,ee,lv,lt,md,ge,am,pk,bd,np,kh,la,mn}.svg",
  { eager: true, query: "?url", import: "default" },
) as Record<string, string>;

const urls: Record<string, string> = {};
for (const [path, url] of Object.entries(files)) urls[path.slice(path.lastIndexOf("/") + 1, -4).toUpperCase()] = url;

function emoji(code: string) {
  return [...code.toUpperCase()].map((c) => String.fromCodePoint(0x1f1e6 + c.charCodeAt(0) - 65)).join("");
}

// Flag shows a country's flag at the given height (px); no code shows a globe.
export function Flag({ code, size = 18, className = "" }: { code?: string; size?: number; className?: string }) {
  const c = code?.toUpperCase();
  if (!c || !/^[A-Z]{2}$/.test(c)) return <Globe size={size} className={`shrink-0 text-muted ${className}`} aria-hidden />;
  const url = urls[c];
  if (!url)
    return (
      <span className={`flag shrink-0 leading-none ${className}`} style={{ fontSize: size }} aria-hidden>
        {emoji(c)}
      </span>
    );
  return (
    <img
      src={url}
      alt=""
      draggable={false}
      className={`flag inline-block shrink-0 rounded-[3px] object-cover shadow-[0_0_0_0.5px_rgb(0_0_0/0.15)] ${className}`}
      style={{ height: size * 0.75, width: size }}
    />
  );
}
