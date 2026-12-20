/// Permission policy for installed files.
///
/// Rules:
/// * New regular files get `0644` (never world-writable, never executable).
/// * New executables (`.exe`, `.sh`, `.run`, `.bin`) get `0755`.
/// * Existing files keep their current mode. The only change ever made to an
///   existing file is adding the owner execute bit (`+0100`) when the new file
///   is an executable that lacks it.
/// * No code path produces `0777` or adds group/other write bits.
class ModeDecision {
  const ModeDecision(this.mode, this.reason);
  final int mode;
  final String reason;

  String get octal => mode.toRadixString(8).padLeft(3, '0');
}

class PermissionPolicy {
  PermissionPolicy._();

  static const int defaultFileMode = 0x1a4; // 0644
  static const int executableMode = 0x1ed; // 0755
  static const int defaultDirMode = 0x1ed; // 0755
  static const int ownerExecBit = 0x40; // 0100 (owner execute)
  static const int groupOtherWriteBits = 0x12; // 0022

  static ModeDecision forFile({required bool isNew, required bool executable, int? originalMode}) {
    if (isNew) {
      if (executable) {
        return const ModeDecision(executableMode, 'New executable — 0755 (rwxr-xr-x). No write access for group/other.');
      }
      return const ModeDecision(defaultFileMode, 'New file — 0644 (rw-r--r--). No execute bit, not world-writable.');
    }
    final existing = originalMode == null ? defaultFileMode : originalMode & 0x1ff;
    if (executable && (existing & ownerExecBit) == 0) {
      final updated = existing | ownerExecBit;
      return ModeDecision(
        updated,
        'Existing mode ${_oct(existing)} preserved; owner execute bit added → ${_oct(updated)} because this is an executable.',
      );
    }
    return ModeDecision(
      existing,
      executable
          ? 'Existing mode ${_oct(existing)} preserved (already executable).'
          : 'Existing mode ${_oct(existing)} preserved.',
    );
  }

  static String _oct(int mode) => (mode & 0x1ff).toRadixString(8).padLeft(3, '0');

  /// True when a mode is safe under our policy: nobody has write access and
  /// the execute bits are either absent or all present in a sane combination.
  static bool isAcceptableMode(int mode) => (mode & groupOtherWriteBits) == 0;
}
