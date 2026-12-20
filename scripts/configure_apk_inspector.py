"""Attach the APK compatibility check to each CI-generated Android shell."""
from pathlib import Path
import re
import sys

package = sys.argv[1]
if package not in {'com.example.football_admin', 'com.example.football_viewer'}:
    raise SystemExit('Unknown NCA package')
directory = Path('android/app/src/main/kotlin').joinpath(*package.split('.'))
activity = directory / 'MainActivity.kt'
source = activity.read_text(encoding='utf-8')
marker = 'super.configureFlutterEngine(flutterEngine)'
if marker in source:
    source = source.replace(marker, marker + '\n        NcaApkInspector.attach(this, flutterEngine)', 1)
else:
    generated = re.search(r'class MainActivity[ \t]*:[ \t]*FlutterActivity\(\)([ \t]*\{)?', source)
    if generated is None:
        raise SystemExit(f'Cannot attach the APK inspector to {activity}')
    old = generated.group(0)
    declaration = old.rstrip(' {')
    source = source.replace(old, declaration + ' {\n'
        '    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {\n'
        '        super.configureFlutterEngine(flutterEngine)\n'
        '        NcaApkInspector.attach(this, flutterEngine)\n'
        '    }\n' + ('' if generated.group(1) else '}'), 1)
    if 'import io.flutter.embedding.engine.FlutterEngine' not in source:
        source = source.replace('import io.flutter.embedding.android.FlutterActivity',
                                'import io.flutter.embedding.android.FlutterActivity\n'
                                'import io.flutter.embedding.engine.FlutterEngine', 1)
template = Path(__file__).with_name('android').joinpath('NcaApkInspector.kt')
(directory / 'NcaApkInspector.kt').write_text(
    template.read_text(encoding='utf-8').replace('__NCA_PACKAGE__', package), encoding='utf-8')
source = source.replace('NcaApkInspector.attach(this, flutterEngine)',
                        'NcaApkInspector.attach(this, flutterEngine)\n'
                        '        NcaNetworkRoute.attach(this, flutterEngine)', 1)
route = template.with_name('NcaNetworkRoute.kt')
(directory / route.name).write_text(
    route.read_text(encoding='utf-8').replace('__NCA_PACKAGE__', package), encoding='utf-8')
activity.write_text(source, encoding='utf-8')
