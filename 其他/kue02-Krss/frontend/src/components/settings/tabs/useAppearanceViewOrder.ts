import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { updateAppearanceSettings } from "@/api";
import {
  DEFAULT_APPEARANCE_VIEW_TYPES,
  normalizeAppearanceViewTypes,
} from "@/lib/appearance-view-types";
import type { AppearanceViewType } from "@/types/settings";

/**
 * 外观「分类视图」的排序 / 显隐 / 保存链路。
 *
 * 抽成独立 hook 便于单测直接接管 onReorder / 隐藏 / 重新添加回调：
 * 界面顺序（orderedTypes）与保存顺序（saveContentTypes 收到的数组）始终同一份，
 * 拖拽重排后 `updateAppearanceSettings` 收到的就是当前界面顺序。
 */
export function useAppearanceViewOrder(
  appearanceSettings?: { contentTypes?: string[] } | null,
) {
  const queryClient = useQueryClient();

  const enabledContentTypes = useMemo(
    () => normalizeAppearanceViewTypes(appearanceSettings?.contentTypes),
    [appearanceSettings],
  );

  const disabledContentTypes = useMemo(
    () =>
      DEFAULT_APPEARANCE_VIEW_TYPES.filter(
        (type) => !enabledContentTypes.includes(type),
      ),
    [enabledContentTypes],
  );

  const [orderedTypes, setOrderedTypes] =
    useState<AppearanceViewType[]>(enabledContentTypes);

  useEffect(() => {
    setOrderedTypes(enabledContentTypes);
  }, [enabledContentTypes]);

  const saveTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(
    () => () => {
      if (saveTimeoutRef.current) clearTimeout(saveTimeoutRef.current);
    },
    [],
  );

  const saveContentTypes = useCallback(
    (nextTypes: AppearanceViewType[]) => {
      if (nextTypes.length === 0) return;
      if (saveTimeoutRef.current) clearTimeout(saveTimeoutRef.current);
      saveTimeoutRef.current = setTimeout(async () => {
        try {
          await updateAppearanceSettings({ contentTypes: nextTypes });
          queryClient.invalidateQueries({ queryKey: ["appearanceSettings"] });
        } catch {
          // 忽略保存失败，保留界面顺序
        }
      }, 150);
    },
    [queryClient],
  );

  const handleReorder = useCallback(
    (nextTypes: AppearanceViewType[]) => {
      setOrderedTypes(nextTypes);
      saveContentTypes(nextTypes);
    },
    [saveContentTypes],
  );

  const handleRemoveType = useCallback(
    (type: AppearanceViewType) => {
      if (orderedTypes.length <= 1) return;
      const nextTypes = orderedTypes.filter((item) => item !== type);
      setOrderedTypes(nextTypes);
      saveContentTypes(nextTypes);
    },
    [orderedTypes, saveContentTypes],
  );

  const handleAddType = useCallback(
    (type: AppearanceViewType) => {
      const nextTypes = [...orderedTypes, type];
      setOrderedTypes(nextTypes);
      saveContentTypes(nextTypes);
    },
    [orderedTypes, saveContentTypes],
  );

  return {
    orderedTypes,
    disabledContentTypes,
    handleReorder,
    handleRemoveType,
    handleAddType,
  };
}
