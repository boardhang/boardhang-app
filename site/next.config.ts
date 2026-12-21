import createMDX from '@next/mdx'
import type { NextConfig } from 'next'
import { photoRemotePatterns } from './lib/gym-photos'
import { APP_URL } from './lib/urls'

// App-shaped paths on the apex belong to the PWA at www.boardhang.app.
// Temporary (307) on purpose: these must never accrue permanence on the apex,
// and a 307 keeps crawlers pointed at www for the app itself.
const appPaths = [
  '/board/:path*',
  // Covers `/boards` itself and everything under it, such as the gym map at `/boards/find`.
  '/boards/:path*',
  '/session/:path*',
  '/lists/:path*',
  '/logbook/:path*',
  '/settings',
]

const nextConfig: NextConfig = {
  pageExtensions: ['ts', 'tsx', 'mdx'],
  images: {
    // The gym photos, the only images the site resizes: the photo bucket of the project the
    // gym list is read from.
    remotePatterns: photoRemotePatterns(process.env),
    // A resized copy is kept seven days. A photo's address is made from its content, so a
    // copy never goes stale; a longer life only means fewer of the plan's image
    // transformations. A photo that is taken down can be served resized for this long:
    // docs/gym-directory.md, "Take a photo down".
    minimumCacheTTL: 60 * 60 * 24 * 7,
  },
  async redirects() {
    return appPaths.map((source) => ({
      source,
      destination: `${APP_URL}${source}`,
      permanent: false,
    }))
  },
}

const withMDX = createMDX({})

export default withMDX(nextConfig)
