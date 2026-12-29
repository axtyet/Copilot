import { useEffect, useState } from "react";
import { api, LinkerError, type Chain } from "../api";
import { changeText, errorText } from "../errors";
import { useT } from "../i18n";
import { errorMessage, Modal, useToast } from "./ui";

// ChainEditor adds a chained line (chain undefined) or changes one. Entry
// choices are lines, groups and chains that do not lead back to the
// chain; exit choices are lines (not chains). An empty name keeps the
// default "<entry> → <exit>", which follows the hops.
export function ChainEditor({
  chain,
  entries,
  exits,
  onClose,
  onDone,
}: {
  chain?: Chain;
  entries: string[];
  exits: string[];
  onClose: () => void;
  onDone: () => void;
}) {
  const { t } = useT();
  const toast = useToast();
  const [name, setName] = useState(chain?.named ? chain.name : "");
  const [entry, setEntry] = useState(chain?.entry ?? "");
  const [exit, setExit] = useState(chain?.exit ?? "");
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string>();
  // A member a subscription dropped is still the chain's: keep it a choice.
  const withCurrent = (list: string[], v: string) => (v && !list.includes(v) ? [v, ...list] : list);
  const save = async () => {
    setBusy(true);
    setProblem(undefined);
    try {
      toast.ok(changeText(await api.setChain({ old: chain?.name, name: name.trim(), entry, exit }), t));
      onDone();
    } catch (e) {
      setProblem(e instanceof LinkerError ? errorText(e.body, t).text : errorMessage(e, t));
    } finally {
      setBusy(false);
    }
  };
  const ready = entry !== "" && exit !== "" && entry !== exit && !busy;
  return (
    <Modal
      title={chain ? t("chain.editTitle", { name: chain.name }) : t("chain.newTitle")}
      onClose={onClose}
      footer={
        <>
          <button className="btn-ghost" onClick={onClose}>
            {t("share.cancel")}
          </button>
          <button className="btn" disabled={!ready} onClick={save} data-chain-save>
            {t("grp.save")}
          </button>
        </>
      }
    >
      <div className="space-y-3 text-[13px]" data-chain-editor>
        <p className="text-[12px] text-muted">{t("chain.hint")}</p>
        <label className="flex items-center gap-3">
          <span className="w-24 shrink-0">{t("chain.entry")}</span>
          <select className="field min-w-0 flex-1" aria-label={t("chain.entry")} value={entry} onChange={(e) => setEntry(e.target.value)} data-chain-entry>
            <option value="" disabled>
              {t("chain.pick")}
            </option>
            {withCurrent(entries, entry).map((v) => (
              <option key={v} value={v}>
                {v}
              </option>
            ))}
          </select>
        </label>
        <p className="ms-[6.75rem] -mt-2 text-[12px] text-muted">{t("chain.entryHint")}</p>
        <label className="flex items-center gap-3">
          <span className="w-24 shrink-0">{t("chain.exit")}</span>
          <select className="field min-w-0 flex-1" aria-label={t("chain.exit")} value={exit} onChange={(e) => setExit(e.target.value)} data-chain-exit>
            <option value="" disabled>
              {t("chain.pick")}
            </option>
            {withCurrent(exits, exit)
              .filter((v) => v !== entry)
              .map((v) => (
                <option key={v} value={v}>
                  {v}
                </option>
              ))}
          </select>
        </label>
        <p className="ms-[6.75rem] -mt-2 text-[12px] text-muted">{t("chain.exitHint")}</p>
        <label className="flex items-center gap-3">
          <span className="w-24 shrink-0">{t("grp.name")}</span>
          <input
            className="field min-w-0 flex-1"
            value={name}
            maxLength={64}
            placeholder={entry && exit ? `${entry} → ${exit}` : t("chain.nameAuto")}
            onChange={(e) => setName(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && ready && save()}
            data-chain-name
          />
        </label>
        {problem && (
          <p className="text-[12px] text-bad" role="alert" data-chain-problem>
            {problem}
          </p>
        )}
      </div>
    </Modal>
  );
}

// DeleteChain asks before removing a chained line. A dry run first says
// whether rules, listeners or other chains still use it; groups that list
// it just lose it.
export function DeleteChain({ name, onClose, onDone }: { name: string; onClose: () => void; onDone: () => void }) {
  const { t } = useT();
  const toast = useToast();
  const [state, setState] = useState<{ ok: true } | { refs: string[]; text: string }>();
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    api.removeChain(name, true).then(
      () => setState({ ok: true }),
      (e) => setState({ refs: e instanceof LinkerError ? (e.body.details ?? []) : [], text: e instanceof LinkerError ? errorText(e.body, t).text : errorMessage(e, t) }),
    );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [name]);
  const remove = async () => {
    setBusy(true);
    try {
      toast.ok(changeText(await api.removeChain(name), t));
      onDone();
    } catch (e) {
      toast.fail(e);
    } finally {
      setBusy(false);
    }
  };
  const inUse = state && !("ok" in state);
  return (
    <Modal
      title={inUse ? t("chain.inUseTitle", { name }) : t("chain.deleteTitle", { name })}
      onClose={onClose}
      footer={
        inUse ? (
          <button className="btn-ghost" onClick={onClose}>
            {t("common.close")}
          </button>
        ) : (
          <>
            <button className="btn-ghost" onClick={onClose}>
              {t("share.cancel")}
            </button>
            <button className="btn bg-bad text-white hover:bg-bad/90" disabled={!state || busy} onClick={remove} data-chain-remove>
              {t("chain.remove")}
            </button>
          </>
        )
      }
    >
      <div className="text-[13px]" data-chain-delete={inUse ? "in-use" : state ? "ok" : "checking"}>
        {!state && <p className="text-muted">{t("page.loading")}</p>}
        {state && "ok" in state && <p>{t("chain.deleteBody")}</p>}
        {state && "refs" in state && (
          <>
            <p>{state.refs.length ? t("chain.inUseBody") : state.text}</p>
            {state.refs.length > 0 && (
              <ul className="mt-2 max-h-64 list-disc space-y-0.5 overflow-y-auto ps-5 text-[12px]">
                {state.refs.map((r) => (
                  <li key={r} className="break-words font-mono">
                    {r}
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </div>
    </Modal>
  );
}
