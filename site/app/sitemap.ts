import type { MetadataRoute } from 'next'
import { gymSitemapPaths } from '@/lib/gym-indexing'
import { directory } from '@/lib/gyms'
import { SITE_URL } from '@/lib/urls'

const base = SITE_URL

export default function sitemap(): MetadataRoute.Sitemap {
  return [
    { url: `${base}/` },
    { url: `${base}/about`, lastModified: '2026-07-26' },
    { url: `${base}/guides` },
    { url: `${base}/guides/moonboard-website-not-working`, lastModified: '2026-07-25' },
    { url: `${base}/privacy`, lastModified: '2026-12-14' },
    // The gym directory: exactly the pages lib/gym-indexing.ts lets search engines index.
    ...gymSitemapPaths(directory).map((path) => ({ url: `${base}${path}` })),
  ]
}
