import type { MetadataRoute } from 'next'
import { gymSitemapPaths } from '@/lib/gym-indexing'
import { getDirectory } from '@/lib/gyms'
import { SITE_URL } from '@/lib/urls'

const base = SITE_URL

// The gym pages come from the gyms table, so the sitemap refreshes with them, once a day.
export const revalidate = 86400

export default async function sitemap(): Promise<MetadataRoute.Sitemap> {
  const directory = await getDirectory()
  return [
    { url: `${base}/` },
    { url: `${base}/about`, lastModified: '2026-07-26' },
    { url: `${base}/guides` },
    { url: `${base}/guides/moonboard-website-not-working`, lastModified: '2026-07-25' },
    { url: `${base}/privacy`, lastModified: '2026-12-19' },
    // The gym directory: exactly the pages lib/gym-indexing.ts lets search engines index.
    ...gymSitemapPaths(directory).map((path) => ({ url: `${base}${path}` })),
  ]
}
