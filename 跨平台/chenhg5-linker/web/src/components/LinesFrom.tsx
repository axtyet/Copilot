import { Check, ChevronDown, Rss } from "lucide-react";
import { api, type Status } from "../api";
import { useApp } from "../state";
import { useT } from "../i18n";
import { changeText } from "../errors";
import { useToast } from "./ui";
import { popoverClass, usePopover } from "./filters";

// sourceName is a source as people read it: the subscription's name, or
// "Added by hand".
export function sourceName(id: string | undefined, status: Status | undefined, t: ReturnType<typeof useT>["t"]): string {
  if (!id) return t("loc.linesAll");
  const src = status?.sources?.find((s) => s.id === id);
  return src?.name || (id === "profile" ? t("loc.manual") : id.replace(/^subscription:/, ""));
}

// useLinesFrom switches the current subscription and says what happened.
export function useLinesFrom() {
  const { status, refresh } = useApp();
  const toast = useToast();
  const { t } = useT();
  return async (source: string) => {
    if ((status?.lines_from ?? "") === source) return;
    try {
      toast.ok(changeText(await api.linesFrom(source), t));
      refresh();
    } catch (e) {
      toast.fail(e);
    }
  };
}

// LinesFromSwitch is the current subscription on the Lines page: which
// source choosing a line and Automatic (fastest) take lines from. Shown
// when there is a subscription to choose.
export function LinesFromSwitch() {
  const { status } = useApp();
  const { t } = useT();
  const use = useLinesFrom();
  const p = usePopover();
  const sources = status?.sources ?? [];
  if (!sources.some((s) => s.name) || sources.length < 2) return null;
  const cur = status?.lines_from ?? "";
  const options = [
    { id: "", label: t("loc.linesAll"), lines: sources.reduce((n, s) => n + s.lines, 0) },
    ...sources.map((s) => ({ id: s.id, label: sourceName(s.id, status, t), lines: s.lines })),
  ];
  return (
    <div className="relative" ref={p.wrapRef} onBlur={p.onBlur}>
      <button
        ref={p.buttonRef}
        className={`btn-ghost max-w-[16rem] ${cur ? "border-accent text-fg" : ""}`}
        aria-expanded={p.open}
        aria-haspopup="dialog"
        onClick={p.toggle}
        data-lines-from-button
      >
        <Rss size={13} className="shrink-0" />
        <span className="truncate">{t("loc.linesFrom", { name: sourceName(cur, status, t) })}</span>
        <ChevronDown size={13} className="shrink-0 text-muted" />
      </button>
      {p.open && (
        <div
          ref={p.panelRef}
          role="dialog"
          aria-label={t("loc.linesTitle")}
          onKeyDown={p.onKeyDown}
          className={`${popoverClass} w-[20rem] space-y-2`}
          style={p.pos}
        >
          <div className="px-1 text-[12px] leading-snug text-muted">{t("loc.linesNote")}</div>
          <div className="space-y-0.5" role="radiogroup" aria-label={t("loc.linesTitle")}>
            {options.map((o) => (
              <button
                key={o.id || "all"}
                role="radio"
                aria-checked={o.id === cur}
                className={`flex w-full items-center gap-2 rounded-lg px-2.5 py-2 text-start text-[13px] hover:bg-fg/[0.05] ${o.id === cur ? "font-medium" : ""}`}
                onClick={() => {
                  p.close(true);
                  use(o.id);
                }}
                data-source={o.id || "all"}
              >
                <span className="flex w-4 shrink-0 justify-center text-accent">{o.id === cur && <Check size={14} />}</span>
                <span dir="auto" className="min-w-0 flex-1 truncate">{o.label}</span>
                <span className="shrink-0 text-[12px] tabular-nums text-muted">{o.lines}</span>
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}

// LinesFromNote says, above the list, that only one source's lines are in
// use, with the way back.
export function LinesFromNote() {
  const { status } = useApp();
  const { t } = useT();
  const use = useLinesFrom();
  const cur = status?.lines_from;
  if (!cur) return null;
  return (
    <div className="flex items-center gap-2 rounded-lg bg-accent/[0.08] px-3 py-2 text-[12.5px]" role="status" data-lines-from>
      <Rss size={13} className="shrink-0 text-accent" />
      <span className="min-w-0 flex-1 truncate">{t("loc.linesOnly", { name: sourceName(cur, status, t) })}</span>
      <button className="shrink-0 text-accent2 hover:underline" onClick={() => use("")}>
        {t("loc.linesBack")}
      </button>
    </div>
  );
}
