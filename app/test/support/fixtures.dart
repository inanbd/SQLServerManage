import 'dart:io';

/// A showplan captured from SQL Server 2022 (test/fixtures/plans).
String planFixture(String name) =>
    File('test/fixtures/plans/$name').readAsStringSync();
