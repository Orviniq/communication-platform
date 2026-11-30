import 'dart:io';

/// Keep exact comparisons with reference images captured on the same host OS.
String goldenPath(String name) =>
    Platform.isLinux ? 'goldens/linux/$name.png' : 'goldens/$name.png';
