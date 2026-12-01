import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_manage/src/files/file_service.dart';

void main() {
  test('uniqueFilePath numbers names that are taken', () {
    final taken = {'/x/Results.csv', '/x/Results (2).csv', '/x/notes'};
    bool exists(String p) => taken.contains(p);
    expect(uniqueFilePath('/x', 'Query.sql', exists), '/x/Query.sql');
    expect(uniqueFilePath('/x', 'Results.csv', exists), '/x/Results (3).csv');
    expect(uniqueFilePath('/x', 'notes', exists), '/x/notes (2)');
    expect(uniqueFilePath('/x', '.hidden', (_) => false), '/x/.hidden');
  });
}
