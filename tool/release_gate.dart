import 'dart:io';

const _required = {'cursor', 'ime', 'wallpaper', 'icons', 'colors', 'sounds'};

// Only complete, isolated application AND restore checks count. See docs/qa/release.md.
const passedByBuild = <String, Set<String>>{'26300.10251': <String>{}};

bool releaseReady(Map<String, Set<String>> passedByBuild) =>
    passedByBuild.entries.any(
      (row) => row.key.trim().isNotEmpty && row.value.containsAll(_required),
    );

void main() {
  if (!releaseReady(passedByBuild)) {
    stderr.writeln('仅限预览版。没有同一构建通过全部六项实机应用和还原检查。');
    exitCode = 1;
    return;
  }
  stdout.writeln('同一构建的六项实机检查已通过，请继续核对整体流程及发布包。');
}
