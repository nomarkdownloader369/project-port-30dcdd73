export type VideoSeo = { title: string; description: string; thumbnailUrl?: string | null; embedUrl?: string; uploadDate?: string; durationSeconds?: number | null };
export function videoHead(video: VideoSeo | null, canonical: string) {
  if (!video) return { meta: [{ title: "Watch video — JavWave" }, { name: "robots", content: "noindex" }] };
  const description = video.description || "Watch this video on JavWave.";
  const schema = { "@context": "https://schema.org", "@type": "VideoObject", name: video.title, description,
    ...(video.thumbnailUrl ? { thumbnailUrl: [video.thumbnailUrl] } : {}),
    ...(video.embedUrl ? { embedUrl: video.embedUrl } : {}),
    ...(video.uploadDate ? { uploadDate: video.uploadDate } : {}),
    ...(video.durationSeconds && video.durationSeconds > 0 ? { duration: `PT${video.durationSeconds}S` } : {}), url: canonical };
  return { meta: [{ title: `${video.title} — JavWave` }, { name: "description", content: description }, { property: "og:title", content: video.title }, { property: "og:description", content: description }, { property: "og:type", content: "video.other" }, { property: "og:url", content: canonical }, { name: "twitter:card", content: "summary_large_image" }, ...(video.thumbnailUrl?.startsWith("https://") ? [{ property: "og:image", content: video.thumbnailUrl }, { name: "twitter:image", content: video.thumbnailUrl }] : []), ...(video.embedUrl ? [{ property: "og:video", content: video.embedUrl }] : [])], links: [{ rel: "canonical", href: canonical }], scripts: video.uploadDate && video.embedUrl ? [{ type: "application/ld+json", children: JSON.stringify(schema).replace(/</g, "\\u003c") }] : [] };
}
