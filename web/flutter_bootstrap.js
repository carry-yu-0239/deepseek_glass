{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: new URL("fallback-fonts/", document.baseURI).href,
  },
});
