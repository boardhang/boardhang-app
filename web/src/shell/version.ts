// Which build this is. The values are baked in by vite.config.ts; the number is the
// `version` in package.json, raised once per release (docs/releases.md).

declare const __APP_VERSION__: string
declare const __APP_COMMIT__: string
declare const __APP_TEST_BUILD__: boolean

export function versionLabel(
  version = __APP_VERSION__,
  commit = __APP_COMMIT__,
  testBuild = __APP_TEST_BUILD__,
): string {
  // Between releases `main` still carries the last release's number, so a test build says so.
  const details = [testBuild && 'test build', commit].filter(Boolean).join(' ')
  return details ? `Version ${version} (${details})` : `Version ${version}`
}
