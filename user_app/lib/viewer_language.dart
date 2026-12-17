import 'package:flutter/widgets.dart';

String viewerText(BuildContext context, String english, String burmese) =>
    Localizations.localeOf(context).languageCode == 'my' ? burmese : english;
