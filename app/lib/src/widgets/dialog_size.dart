import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// [preferred] dialog width, shrunk to fit narrow (phone) screens.
double dialogWidth(BuildContext context, double preferred) =>
    math.min(preferred, MediaQuery.sizeOf(context).width - 64);

/// [preferred] dialog content height, shrunk to fit short screens.
double dialogHeight(BuildContext context, double preferred) =>
    math.min(preferred, MediaQuery.sizeOf(context).height - 200);
