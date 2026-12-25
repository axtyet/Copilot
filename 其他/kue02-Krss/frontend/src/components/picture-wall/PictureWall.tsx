/**
 * 图片视图 · 第四档「照片墙」（31-1）
 *
 * 铺的是**照片本身**，不按条目分组（用户原话：「这个就按照照片来吧，有多少照片就铺多少张，
 * 不需要按照条目一条一条的」）—— 把当前视图已加载条目的照片按顺序去重收一遍，
 * 封顶 `WALL_MAX_TILES` 张（图集张数平方增长，超了显存顶不住），交给
 * `components/block/art-gallery.tsx`（obsidianui art-gallery 原件）。
 *
 * `three` 走 `React.lazy` 动态 import ⇒ 只在真开这一档时才加载，其它视图首屏包不变。
 */
import { Suspense, lazy, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { ImageOff } from "lucide-react";
import { getEntryImages } from "@/lib/extract-images";
import { collectWallPhotos, WALL_MAX_TILES } from "@/lib/picture-wall";
import { useUISettingKey } from "@/hooks/useUISettings";
import type { Entry, Feed } from "@/types/api";

/** three.js 只在开这一档时加载 */
const ArtGallery = lazy(() => import("@/components/block/art-gallery"));

interface PictureWallProps {
  items: { entry: Entry; feed?: Feed }[];
  className?: string;
}

function WallSpinner() {
  return (
    <div
      data-picture-wall-loading="true"
      className="flex h-full w-full items-center justify-center bg-black"
    >
      <div className="size-6 animate-spin rounded-full border-2 border-primary border-t-transparent" />
    </div>
  );
}

export function PictureWall({ items, className }: PictureWallProps) {
  const { t } = useTranslation();
  /* 照片墙是 WebGL 图集，单张照片无法各挂一层模糊 —— 为避免把同墙里非 R18 的
     照片一起糊掉，这里改为「把 R18 订阅的照片整批剔除、不进图集」，既不会泄露
     R18，也不会误伤普通照片。被剔除的数量用于空墙时的提示文案。 */
  const r18Protection = useUISettingKey("r18Protection");

  const { photos, hiddenCount } = useMemo(() => {
    const urls: string[] = [];
    let hidden = 0;
    for (const { entry, feed } of items) {
      if (r18Protection && feed?.isR18) {
        hidden += 1;
        continue;
      }
      urls.push(
        ...getEntryImages(entry.thumbnailUrl, entry.content, entry.url ?? undefined),
      );
    }
    return { photos: collectWallPhotos(urls), hiddenCount: hidden };
  }, [items, r18Protection]);

  /* 照片集变了就重挂载画廊（图集要整块重做；见 art-gallery.tsx 的 ready 注释） */
  const sceneKey = useMemo(() => photos.join("|"), [photos]);

  return (
    <div
      data-picture-wall="true"
      data-picture-wall-count={photos.length}
      data-picture-wall-max={WALL_MAX_TILES}
      className={className ?? "h-full w-full"}
    >
      {photos.length === 0 ? (
        <div className="flex h-full w-full flex-col items-center justify-center gap-2 bg-black text-white/40">
          <ImageOff className="size-16" strokeWidth={1.5} />
          <p className="text-sm">
            {hiddenCount > 0
              ? t("appearance_view.picture_wall_r18_hidden")
              : t("appearance_view.picture_wall_empty")}
          </p>
        </div>
      ) : (
        <Suspense fallback={<WallSpinner />}>
          <ArtGallery
            key={sceneKey}
            images={photos}
            hint={t("appearance_view.picture_wall_hint")}
            unsupportedNote={t("appearance_view.picture_wall_no_webgl")}
            className="h-full w-full"
          />
        </Suspense>
      )}
    </div>
  );
}
