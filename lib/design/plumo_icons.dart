import 'package:material_ui/material_ui.dart';

/// Every icon the app shows, by meaning.
///
/// One family, outline style (D-15). `material_ui` ships the classic
/// Material Icons font, not Material Symbols, so these are its outlined
/// variants. Swapping the set means changing this file only.
abstract final class PlumoIcons {
  static const IconData add = Icons.add;
  static const IconData check = Icons.check;
  static const IconData chevronRight = Icons.chevron_right;
  static const IconData close = Icons.close;
  static const IconData closeOthers = Icons.tab_unselected;
  static const IconData collapseAll = Icons.unfold_less;
  static const IconData copy = Icons.content_copy_outlined;
  static const IconData cut = Icons.content_cut;
  static const IconData bold = Icons.format_bold;

  /// Links that come in: backlinks.
  static const IconData backlinks = Icons.call_received;
  static const IconData bulletList = Icons.format_list_bulleted;
  static const IconData heading = Icons.title;
  static const IconData italic = Icons.format_italic;
  static const IconData link = Icons.link;
  static const IconData redo = Icons.redo;
  static const IconData undo = Icons.undo;
  static const IconData appearance = Icons.contrast_outlined;
  static const IconData delete = Icons.delete_outline;
  static const IconData edit = Icons.edit_outlined;
  static const IconData error = Icons.error_outline;
  static const IconData expand = Icons.expand_more;
  static const IconData findNext = Icons.keyboard_arrow_down;
  static const IconData findPrevious = Icons.keyboard_arrow_up;
  static const IconData folder = Icons.folder_outlined;
  static const IconData folderOpen = Icons.folder_open_outlined;
  static const IconData folderUp = Icons.arrow_upward;
  static const IconData home = Icons.home_outlined;
  static const IconData info = Icons.info_outline;
  static const IconData more = Icons.more_horiz;
  static const IconData move = Icons.drive_file_move_outlined;
  static const IconData newFolder = Icons.create_new_folder_outlined;
  static const IconData newNote = Icons.note_add_outlined;
  static const IconData note = Icons.description_outlined;
  static const IconData tag = Icons.tag;
  static const IconData paste = Icons.content_paste;
  static const IconData read = Icons.menu_book_outlined;
  static const IconData refresh = Icons.refresh;
  static const IconData rename = Icons.drive_file_rename_outline;
  static const IconData reopen = Icons.history;
  static const IconData reveal = Icons.folder_open_outlined;
  static const IconData removeFromList = Icons.playlist_remove;
  static const IconData saved = Icons.check;
  static const IconData search = Icons.search;
  static const IconData selectAll = Icons.select_all;
  static const IconData saving = Icons.sync;
  static const IconData sidebar = Icons.view_sidebar_outlined;
  static const IconData sourceBesideReading = Icons.vertical_split_outlined;
  static const IconData splitDown = Icons.horizontal_split_outlined;
  static const IconData splitRight = Icons.vertical_split_outlined;
  static const IconData settings = Icons.settings_outlined;
  static const IconData sync = Icons.cloud_sync_outlined;

  /// A file that sync leaves on this device (attachments until M10).
  static const IconData notSynced = Icons.cloud_off_outlined;

  /// Opens a page in the system browser.
  static const IconData externalLink = Icons.open_in_new;

  /// Gets a vault that exists remotely onto this device.
  static const IconData download = Icons.cloud_download_outlined;

  /// Everything here is on the remote too.
  static const IconData synced = Icons.cloud_done_outlined;
  static const IconData taskDone = Icons.check_box_outlined;
  static const IconData taskOpen = Icons.check_box_outline_blank;
  static const IconData vault = Icons.book_outlined;
  static const IconData vaultMissing = Icons.report_problem_outlined;
  static const IconData viewMode = Icons.visibility_outlined;
  static const IconData warning = Icons.warning_amber_outlined;
}
