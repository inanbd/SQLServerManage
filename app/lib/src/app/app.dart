import 'package:material_ui/material_ui.dart';

import '../shell/main_window.dart';
import '../theme/app_theme.dart';

class QueryKiteApp extends StatelessWidget {
  const QueryKiteApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'QueryKite',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: const MainWindow(),
    );
  }
}
