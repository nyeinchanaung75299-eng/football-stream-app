{{flutter_js}}
{{flutter_build_config}}

// W-46: checked-in Admin bootstrap (mirrors user_app/web/flutter_bootstrap.js)
// so the Admin web platform is complete in the repo and CI no longer runs
// `flutter create --platforms=web`, which could silently replace the custom
// shell/icons/manifest with template files.
// A new release must load its entrypoint even while a previous main.dart.js
// remains in the browser cache. Repeat visits to the same release stay cached.
const bootstrapUrl = document.currentScript?.src;
const version = bootstrapUrl
  ? new URL(bootstrapUrl, document.baseURI).searchParams.get('v') : null;
if (version) {
  for (const build of _flutter.buildConfig.builds) {
    if (build.mainJsPath) {
      const url = new URL(build.mainJsPath, document.baseURI);
      url.searchParams.set('v', version);
      build.mainJsPath = url.href;
    }
  }
}

try {
  Promise.resolve(_flutter.loader.load({
    // W3-16: the stamp step renames canvaskit/ to canvaskit-<build>/ so
    // the engine files are build-addressed and immutable-cacheable
    // instead of an unstamped mixed-version risk. Unstamped local runs
    // keep the default canvaskit/ directory.
    config: version ? {
      canvasKitBaseUrl: new URL('canvaskit-' + version + '/',
        document.baseURI).href,
    } : {},
    onEntrypointLoaded: async (engineInitializer) => {
      try {
        const appRunner = await engineInitializer.initializeEngine();
        await appRunner.runApp();
      } catch (_) {
        window.ncaAdminBootFail?.();
      }
    },
  })).catch(() => window.ncaAdminBootFail?.());
} catch (_) {
  window.ncaAdminBootFail?.();
}
