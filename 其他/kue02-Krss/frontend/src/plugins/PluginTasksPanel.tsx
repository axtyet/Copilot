import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Chip, Disclosure } from "@heroui/react";
import { showToast } from "@/stores/toast-store";
import { cancelPluginTask, fetchPluginTasks } from "./api";
import type { PluginTask, PluginTaskStatus } from "./types";

/**
 * 插件后台任务面板（P4-3，已安装卡片内）。
 *
 * 拉取该插件最近的后台任务，展示状态 / 进度 / 错误；排队中或运行中的任务可取消。
 * 有非终态任务时每 3s 轮询一次；组件卸载（或换插件）时清掉定时器，不再请求。
 */
const POLL_INTERVAL_MS = 3000;

const STATUS_COLOR: Record<PluginTaskStatus, "default" | "accent" | "success" | "danger" | "warning"> = {
  queued: "default",
  running: "accent",
  done: "success",
  failed: "danger",
  cancelled: "warning",
};

export function PluginTasksPanel({ pluginId }: { pluginId: string }) {
  const { t } = useTranslation();
  const [tasks, setTasks] = useState<PluginTask[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [cancellingId, setCancellingId] = useState<string | null>(null);
  const timerRef = useRef<number | null>(null);

  const refresh = useCallback(async () => {
    try {
      const list = await fetchPluginTasks(pluginId);
      setTasks(list);
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      setLoaded(true);
    }
  }, [pluginId]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  // 有非终态任务才挂轮询；拉取失败（插件已卸载 / 404）或卸载 / 换插件时清掉，不再无限轮询。
  useEffect(() => {
    const active =
      !failed &&
      tasks.some((task) => task.status === "queued" || task.status === "running");
    if (!active) {
      if (timerRef.current !== null) {
        window.clearInterval(timerRef.current);
        timerRef.current = null;
      }
      return;
    }
    timerRef.current = window.setInterval(() => {
      void refresh();
    }, POLL_INTERVAL_MS);
    return () => {
      if (timerRef.current !== null) {
        window.clearInterval(timerRef.current);
        timerRef.current = null;
      }
    };
  }, [tasks, refresh, failed]);

  const cancel = async (taskId: string) => {
    setCancellingId(taskId);
    try {
      await cancelPluginTask(pluginId, taskId);
      await refresh();
    } catch (error) {
      showToast(
        `${t("plugins.tasks_cancel_failed")}：${error instanceof Error ? error.message : ""}`,
      );
    } finally {
      setCancellingId(null);
    }
  };

  if (failed || !loaded) return null;
  if (tasks.length === 0) return null;

  const activeCount = tasks.filter(
    (task) => task.status === "queued" || task.status === "running",
  ).length;

  return (
    <div data-slot="plugin-tasks" className="mt-2">
      <Disclosure className="rounded-xl border border-border bg-card">
        <Disclosure.Heading>
          <Disclosure.Trigger
            className="flex w-full items-center gap-2 px-3 py-2.5 text-left"
            aria-label={t("plugins.tasks_title")}
          >
            <span className="text-xs font-medium">{t("plugins.tasks_title")}</span>
            <span className="text-[10.5px] tabular-nums text-muted-foreground">
              {t("plugins.tasks_summary", { active: activeCount, total: tasks.length })}
            </span>
            <Disclosure.Indicator className="ml-auto size-4 text-muted-foreground" />
          </Disclosure.Trigger>
        </Disclosure.Heading>
        <Disclosure.Content>
          <Disclosure.Body className="space-y-2 px-3 pb-3">
            {tasks.map((task) => {
              const active = task.status === "queued" || task.status === "running";
              return (
                <div
                  key={task.id}
                  data-slot="plugin-task-row"
                  data-status={task.status}
                  className="flex items-center gap-2 rounded-md px-2 py-1.5"
                >
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-xs text-foreground">
                      {task.handler}
                    </span>
                    {task.error ? (
                      <span className="block text-[10.5px] text-destructive">
                        {task.error}
                      </span>
                    ) : null}
                  </span>
                  {task.status === "running" && task.progress > 0 ? (
                    <span className="h-1 w-16 overflow-hidden rounded-full bg-secondary">
                      <span
                        className="block h-full rounded-full bg-primary"
                        style={{ width: `${Math.min(100, task.progress)}%` }}
                      />
                    </span>
                  ) : null}
                  <Chip size="sm" color={STATUS_COLOR[task.status]}>
                    {t(`plugins.task_status_${task.status}`)}
                  </Chip>
                  {active ? (
                    <Button
                      size="sm"
                      variant="outline"
                      isDisabled={cancellingId === task.id}
                      onPress={() => void cancel(task.id)}
                    >
                      {t("plugins.tasks_cancel")}
                    </Button>
                  ) : null}
                </div>
              );
            })}
          </Disclosure.Body>
        </Disclosure.Content>
      </Disclosure>
    </div>
  );
}
