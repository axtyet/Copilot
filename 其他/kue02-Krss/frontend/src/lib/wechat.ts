/** 判断是否为微信公众号文章地址（与后端 wechatread 插件的接管范围一致）。 */
export function isWeChatArticleUrl(url: string | null | undefined): boolean {
  if (!url) return false;
  try {
    const host = new URL(url).hostname.toLowerCase();
    return host === "mp.weixin.qq.com" || host === "weixin.qq.com";
  } catch {
    return false;
  }
}
