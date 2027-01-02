import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  AlertDialog,
  Button,
  Spinner,
} from "@heroui/react";
import { Compass, Sparkles, CircleX } from "lucide-react";
import {
  clearReadingProfileLearned,
  getRecommendPreferences,
  getReadingProfile,
  learnReadingProfile,
  listRecommendConstraints,
  deleteRecommendConstraint,
  updateRecommendPreferences,
} from "@/api";
import type { ReadingProfile } from "@/api";
import type {
  RecommendationPreferences,
  RecommendConstraint,
  EntryListParams,
} from "@/types/api";
import { queryClient } from "@/lib/queryClient";
import { SectionCard, SettingRow } from "@/components/settings/settings-primitives";
import { SegmentedControl } from "@/components/ui/segmented-control";
import {
  MemoryProviderSection,
  ProfileEffectiveInfo,
  QualitySection,
} from "@/components/settings/tabs/RecommendAdvancedSections";
import { showToast } from "@/stores/toast-store";
import { formatDateTime } from "@/lib/table-utils";

type ExplorationLevel = RecommendationPreferences["explorationLevel"];

const LEVEL_OPTIONS: { value: ExplorationLevel; key: ExplorationLevel }[] = [
  { value: "less", key: "less" },
  { value: "standard", key: "standard" },
  { value: "more", key: "more" },
];

function errorText(error: unknown, fallback: string): string {
  return error instanceof Error ? error.message : fallback;
}

/** 画像 / 约束变更后让推荐视图按新记忆重排。 */
function invalidateRecommendedQueries() {
  void queryClient.invalidateQueries({
    predicate: (query) => {
      if (query.queryKey[0] !== "entries") return false;
      const params = query.queryKey[1];
      return (
        typeof params === "object" &&
        params !== null &&
        (params as EntryListParams).contentType === "recommended"
      );
    },
  });
  void queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
}

/**
 * 推荐设置页：五张标准设置卡，依次为排序与探索、阅读画像、已减少的、内容质量、外部记忆。
 * 旧的规则与实验、简报、影子规则、规则建议、手动档位、标签管理、自定义画像提示词均已移除。
 */
export function RecommendSettings() {
  const { t } = useTranslation();

  const [prefs, setPrefs] = useState<RecommendationPreferences | null>(null);
  const [savingLevel, setSavingLevel] = useState(false);

  const [profile, setProfile] = useState<ReadingProfile | null>(null);
  const [profileLoading, setProfileLoading] = useState(true);
  const [profileError, setProfileError] = useState<string | null>(null);
  const [actionPending, setActionPending] = useState<"learn" | "clear" | null>(null);
  const [clearOpen, setClearOpen] = useState(false);

  const [constraints, setConstraints] = useState<RecommendConstraint[]>([]);
  const [constraintsLoading, setConstraintsLoading] = useState(true);
  const [undoingId, setUndoingId] = useState<number | string | null>(null);

  const load = useCallback(async () => {
    setProfileLoading(true);
    setConstraintsLoading(true);
    setProfileError(null);
    try {
      const [loadedPrefs, loadedProfile, loadedConstraints] = await Promise.all([
        getRecommendPreferences().catch(() => null),
        getReadingProfile().catch(() => null),
        listRecommendConstraints().catch(() => ({ items: [] })),
      ]);
      setPrefs(loadedPrefs);
      setProfile(loadedProfile);
      setConstraints(loadedConstraints.items);
    } finally {
      setProfileLoading(false);
      setConstraintsLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const saveLevel = async (level: ExplorationLevel) => {
    if (savingLevel) return;
    const previous = prefs?.explorationLevel;
    setPrefs((prev) => (prev ? { ...prev, explorationLevel: level } : prev));
    setSavingLevel(true);
    try {
      const saved = await updateRecommendPreferences({ explorationLevel: level });
      setPrefs(saved);
    } catch (error) {
      if (previous) setPrefs((prev) => (prev ? { ...prev, explorationLevel: previous } : prev));
      showToast(errorText(error, t("recommend_settings.save_failed")));
    } finally {
      setSavingLevel(false);
    }
  };

  const handleLearn = async () => {
    if (actionPending) return;
    setActionPending("learn");
    setProfileError(null);
    try {
      const result = await learnReadingProfile();
      setProfile({
        learned: result.learned,
        learnedAt: result.learnedAt,
        shortTerm: result.shortTerm ?? "",
        shortTermAt: result.shortTermAt ?? "",
      });
      invalidateRecommendedQueries();
      showToast(t("recommend_settings.profile_rebuild_success"));
    } catch (error) {
      setProfileError(errorText(error, t("recommend_settings.profile_learn_failed")));
    } finally {
      setActionPending(null);
    }
  };

  const handleClear = async () => {
    if (actionPending) return;
    setActionPending("clear");
    setProfileError(null);
    try {
      await clearReadingProfileLearned();
      setProfile({ learned: "", learnedAt: "" });
      invalidateRecommendedQueries();
      showToast(t("recommend_settings.profile_clear_success"));
    } catch (error) {
      setProfileError(errorText(error, t("recommend_settings.profile_clear_failed")));
    } finally {
      setActionPending(null);
      setClearOpen(false);
    }
  };

  const handleUndo = async (constraint: RecommendConstraint) => {
    if (undoingId !== null) return;
    const constraintId = constraint.id;
    setUndoingId(constraintId);
    try {
      await deleteRecommendConstraint(constraintId);
      setConstraints((list) =>
        list.filter((item) => String(item.id) !== String(constraintId)),
      );
      invalidateRecommendedQueries();
      showToast(t("recommend_settings.constraint_undone"));
    } catch (error) {
      showToast(errorText(error, t("recommend_settings.constraint_undo_failed")));
      void load();
    } finally {
      setUndoingId(null);
    }
  };

  const levelValue = prefs?.explorationLevel ?? "standard";

  return (
    <div className="space-y-4 px-6 pb-4 pt-5 max-sm:px-4 max-sm:pt-3">
      {/* 排序与探索 */}
      <SectionCard
        dataTestId="recommend-card-explore"
        icon={<Compass className="size-4" aria-hidden="true" />}
        title={t("recommend_settings.group_explore_title")}
        description={t("recommend_settings.exploration_desc")}
      >
        <SettingRow label={t("recommend_settings.exploration_label")}>
          <SegmentedControl<ExplorationLevel>
            ariaLabel={t("recommend_settings.exploration_label")}
            value={levelValue}
            onValueChange={(next) => void saveLevel(next)}
            options={LEVEL_OPTIONS.map((option) => ({
              value: option.value,
              label: t(`recommend_settings.exploration_${option.key}`),
            }))}
          />
          {savingLevel ? <Spinner size="sm" /> : null}
        </SettingRow>
      </SectionCard>

      {/* 阅读画像：生效场景 + 长期画像 + 短期变化 */}
      <SectionCard
        dataTestId="recommend-card-profile"
        icon={<Sparkles className="size-4" aria-hidden="true" />}
        title={t("recommend_settings.profile_section")}
        description={t("recommend_settings.profile_desc")}
        action={
          <div className="flex flex-wrap items-center gap-2">
            <Button
              size="sm"
              variant="outline"
              isDisabled={actionPending !== null || profileLoading}
              onPress={() => void handleLearn()}
            >
              {actionPending === "learn" ? <Spinner size="sm" /> : null}
              {t("recommend_settings.profile_rebuild")}
            </Button>
            <Button
              size="sm"
              variant="outline"
              isDisabled={actionPending !== null || profileLoading || !profile?.learned}
              onPress={() => setClearOpen(true)}
            >
              {t("recommend_settings.profile_clear")}
            </Button>
          </div>
        }
      >
        <div className="space-y-3 px-1 py-2.5">
          <ProfileEffectiveInfo />

          {profileLoading ? (
            <div className="flex items-center gap-2 py-1 text-xs text-muted-foreground">
              <Spinner size="sm" />
              {t("recommend_settings.profile_loading")}
            </div>
          ) : (
            <div className="space-y-2.5">
              {profile?.learned ? (
                <div>
                  <div className="flex flex-wrap items-baseline justify-between gap-x-2 gap-y-0.5">
                    <span className="text-xs font-medium text-foreground">
                      {t("recommend_settings.profile_learned_label")}
                    </span>
                    {profile.learnedAt && (
                      <span className="text-[11px] text-muted-foreground">
                        {t("recommend_settings.profile_updated_at", {
                          time: formatDateTime(profile.learnedAt),
                        })}
                      </span>
                    )}
                  </div>
                  <div
                    data-testid="reading-profile-learned"
                    className="mt-1.5 max-h-56 overflow-y-auto whitespace-pre-wrap break-words rounded-field bg-secondary/30 px-3 py-2.5 text-sm leading-relaxed text-foreground/90"
                  >
                    {profile.learned}
                  </div>
                </div>
              ) : (
                <p className="text-xs leading-relaxed text-muted-foreground">
                  {t("recommend_settings.profile_learned_empty")}
                </p>
              )}
              {profile?.shortTerm ? (
                <div className="rounded-field bg-secondary/20 px-3 py-2">
                  <div className="flex flex-wrap items-baseline justify-between gap-x-2 gap-y-0.5">
                    <span className="text-xs font-medium text-foreground">
                      {t("recommend_settings.profile_short_term_label")}
                    </span>
                    {profile.shortTermAt && (
                      <span className="text-[11px] text-muted-foreground">
                        {formatDateTime(profile.shortTermAt)}
                      </span>
                    )}
                  </div>
                  <p className="mt-1 whitespace-pre-wrap break-words text-xs leading-relaxed text-foreground/85">
                    {profile.shortTerm}
                  </p>
                </div>
              ) : null}
              {profileError ? (
                <p className="rounded-field bg-destructive/10 px-3 py-2 text-xs text-destructive">
                  {profileError}
                </p>
              ) : null}
            </div>
          )}
        </div>
      </SectionCard>

      {/* 已减少的（少看约束，可撤销） */}
      <SectionCard
        dataTestId="recommend-card-constraints"
        icon={<CircleX className="size-4" aria-hidden="true" />}
        title={t("recommend_settings.constraints_title")}
        description={t("recommend_settings.constraints_desc")}
      >
        {constraintsLoading ? (
          <div className="flex items-center gap-2 py-3 text-xs text-muted-foreground">
            <Spinner size="sm" />
            {t("recommend_settings.loading")}
          </div>
        ) : constraints.length === 0 ? (
          <p className="py-3 text-xs leading-relaxed text-muted-foreground">
            {t("recommend_settings.constraints_empty")}
          </p>
        ) : (
          <ul className="divide-y divide-border/50">
            {constraints.map((constraint) => (
              <li
                key={constraint.id}
                className="flex min-h-12 flex-wrap items-center justify-between gap-x-3 gap-y-1.5 py-2.5"
              >
                <div className="min-w-0 text-sm text-foreground">
                  <span className="text-muted-foreground">
                    {t(`recommend_settings.constraint_dimension_${constraint.dimension}`)}
                  </span>
                  <span className="mx-1.5 text-muted-foreground/50">·</span>
                  <span className="break-words">{constraint.label || constraint.value}</span>
                  {constraint.expiresAt ? (
                    <span className="ml-1.5 text-[11px] text-muted-foreground/70">
                      {t("recommend_settings.constraint_expires_at", {
                        time: formatDateTime(constraint.expiresAt),
                      })}
                    </span>
                  ) : null}
                </div>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={undoingId !== null}
                  onPress={() => void handleUndo(constraint)}
                >
                  {undoingId !== null && String(undoingId) === String(constraint.id) ? (
                    <Spinner size="sm" />
                  ) : null}
                  {t("recommend_settings.constraint_undo")}
                </Button>
              </li>
            ))}
          </ul>
        )}
      </SectionCard>

      {/* 内容质量：全文重打分 + 历史质量记录 */}
      <QualitySection />

      {/* 外部记忆（可选） */}
      <MemoryProviderSection />

      {/* 清空画像二次确认 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={clearOpen}
          onOpenChange={(open) => {
            if (!open) setClearOpen(false);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("recommend_settings.profile_clear")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("recommend_settings.profile_clear_confirm")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setClearOpen(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={actionPending !== null}
                  onPress={() => void handleClear()}
                >
                  {actionPending === "clear" ? <Spinner size="sm" /> : null}
                  {t("recommend_settings.profile_clear")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </div>
  );
}
