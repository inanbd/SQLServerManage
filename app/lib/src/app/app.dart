import 'package:material_ui/material_ui.dart';

import '../shell/main_window.dart';
import '../theme/app_theme.dart';

class SqlServerManageApp extends StatelessWidget {
  const SqlServerManageApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SQLServerManage',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: const MainWindow(),
    );
  }
}
