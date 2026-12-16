// Prints the scriptlets a uBlock Origin checkout registers, as uBO itself
// builds them: each registered function's `toString()`, its aliases, the
// names it depends on and whether it needs trust. The reference the Dart
// converter (lib/services/scriptlet_bundle_engine.dart) is held to by
// test/scriptlet_bundle_engine_test.dart when UBO_CHECKOUT names a checkout.
const root = process.argv[2];
const { builtinScriptlets } = await import(`${root}/src/js/resources/scriptlets.js`);
const out = {};
for (const d of builtinScriptlets) {
  out[d.name] = {
    source: d.fn.toString(),
    aliases: d.aliases ?? [],
    dependencies: d.dependencies ?? [],
    trusted: d.requiresTrust === true,
  };
}
process.stdout.write(JSON.stringify(out));
