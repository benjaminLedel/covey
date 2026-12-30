import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// One icon, two drawings: the Cupertino set (SF Symbols' shapes) on Apple
/// platforms, Material elsewhere. A web icon set on an iPhone is the first
/// thing that makes a native app read as ported (ios.md).
class AppIcon {
  const AppIcon(this.material, this.apple);

  final IconData material;
  final IconData apple;

  IconData of(BuildContext context) => isApple(context) ? apple : material;
}

bool isApple(BuildContext context) {
  final p = Theme.of(context).platform;
  return p == TargetPlatform.iOS || p == TargetPlatform.macOS;
}

abstract final class AppIcons {
  static const team = AppIcon(Icons.people_alt_outlined, CupertinoIcons.person_2);
  static const notes = AppIcon(Icons.edit_note_rounded, CupertinoIcons.square_pencil);
  static const inbox = AppIcon(Icons.inbox_outlined, CupertinoIcons.tray);
  static const add = AppIcon(Icons.add_rounded, CupertinoIcons.add);
  static const chevron = AppIcon(Icons.chevron_right_rounded, CupertinoIcons.chevron_right);
  static const summary = AppIcon(Icons.auto_awesome_outlined, CupertinoIcons.sparkles);
  static const send = AppIcon(Icons.arrow_upward_rounded, CupertinoIcons.arrow_up);
  static const reply = AppIcon(Icons.reply_rounded, CupertinoIcons.reply);
  static const close = AppIcon(Icons.close_rounded, CupertinoIcons.xmark);
  static const delete = AppIcon(Icons.delete_outline_rounded, CupertinoIcons.trash);
  static const mic = AppIcon(Icons.mic_none_rounded, CupertinoIcons.mic);
  static const micOff = AppIcon(Icons.mic_off_rounded, CupertinoIcons.mic_slash);
  static const call = AppIcon(Icons.call_outlined, CupertinoIcons.phone);
  static const hangUp = AppIcon(Icons.call_end_rounded, CupertinoIcons.phone_down_fill);
  static const stop = AppIcon(Icons.stop_rounded, CupertinoIcons.stop_fill);
  static const pause = AppIcon(Icons.pause_rounded, CupertinoIcons.pause_fill);
  static const resume = AppIcon(Icons.mic_rounded, CupertinoIcons.mic_fill);
  static const record = AppIcon(Icons.circle, CupertinoIcons.circle_fill);
  static const scan = AppIcon(Icons.qr_code_scanner, CupertinoIcons.qrcode_viewfinder);
  static const checkOpen = AppIcon(Icons.check_box_outline_blank_rounded, CupertinoIcons.square);
  static const checkDone = AppIcon(Icons.check_box_rounded, CupertinoIcons.checkmark_square_fill);
  static const kindText = AppIcon(Icons.notes_rounded, CupertinoIcons.doc_text);
  static const kindVoice = AppIcon(Icons.graphic_eq_rounded, CupertinoIcons.waveform);
  static const search = AppIcon(Icons.search_rounded, CupertinoIcons.search);
  static const clear = AppIcon(Icons.cancel_rounded, CupertinoIcons.clear_circled_solid);
  static const camera = AppIcon(Icons.photo_camera_outlined, CupertinoIcons.camera);
  static const photo = AppIcon(Icons.photo_library_outlined, CupertinoIcons.photo_on_rectangle);
  static const attach = AppIcon(Icons.attach_file_rounded, CupertinoIcons.paperclip);
  static const file = AppIcon(Icons.insert_drive_file_outlined, CupertinoIcons.doc);
  static const video = AppIcon(Icons.play_circle_outline_rounded, CupertinoIcons.play_circle);
  static const save = AppIcon(Icons.download_rounded, CupertinoIcons.arrow_down_to_line);
  static const kindMeeting = AppIcon(Icons.groups_2_outlined, CupertinoIcons.person_3);
  static const picked = AppIcon(Icons.check_circle_rounded, CupertinoIcons.checkmark_alt_circle_fill);
  static const unpicked = AppIcon(Icons.radio_button_unchecked_rounded, CupertinoIcons.circle);

  /// The agent's panel beside the conversation, and its tasks (#869).
  static const panel = AppIcon(Icons.view_sidebar_outlined, CupertinoIcons.sidebar_right);
  static const tasks = AppIcon(Icons.checklist_rounded, CupertinoIcons.list_bullet);

  /// The workplace, the memory and the activity in the panel (#873).
  static const folder = AppIcon(Icons.folder_outlined, CupertinoIcons.folder);
  static const more = AppIcon(Icons.more_horiz_rounded, CupertinoIcons.ellipsis);
  static const link = AppIcon(Icons.link_rounded, CupertinoIcons.link);
  static const bolt = AppIcon(Icons.bolt_outlined, CupertinoIcons.bolt);
  static const moon = AppIcon(Icons.bedtime_outlined, CupertinoIcons.moon);
  static const done = AppIcon(Icons.check_rounded, CupertinoIcons.checkmark);
  static const shield = AppIcon(Icons.shield_outlined, CupertinoIcons.shield);
  static const key = AppIcon(Icons.key_outlined, CupertinoIcons.lock_open);
  static const warning = AppIcon(Icons.error_rounded, CupertinoIcons.exclamationmark_circle_fill);
  static const clock = AppIcon(Icons.schedule_rounded, CupertinoIcons.clock);
  static const flag = AppIcon(Icons.flag_outlined, CupertinoIcons.flag);
  static const block = AppIcon(Icons.block_rounded, CupertinoIcons.nosign);
  static const info = AppIcon(Icons.info_outline_rounded, CupertinoIcons.info);
  static const layers = AppIcon(Icons.layers_outlined, CupertinoIcons.square_stack_3d_up);
  static const box = AppIcon(Icons.inventory_2_outlined, CupertinoIcons.cube_box);
  static const flow = AppIcon(Icons.account_tree_outlined, CupertinoIcons.arrow_branch);
  static const chart = AppIcon(Icons.bar_chart_rounded, CupertinoIcons.chart_bar);
  static const book = AppIcon(Icons.menu_book_outlined, CupertinoIcons.book);
  static const voice = AppIcon(Icons.graphic_eq_rounded, CupertinoIcons.waveform);
  static const globe = AppIcon(Icons.public_rounded, CupertinoIcons.globe);
  static const log = AppIcon(Icons.assignment_outlined, CupertinoIcons.doc_text);
  static const traffic = AppIcon(Icons.swap_horiz_rounded, CupertinoIcons.arrow_right_arrow_left);
  static const person = AppIcon(Icons.person_outline_rounded, CupertinoIcons.person);
  static const organisation = AppIcon(Icons.apartment_rounded, CupertinoIcons.building_2_fill);

  /// The areas of the settings (#899).
  static const eye = AppIcon(Icons.visibility_outlined, CupertinoIcons.eye);
  static const bell = AppIcon(Icons.notifications_none_rounded, CupertinoIcons.bell);
  static const wrench = AppIcon(Icons.build_outlined, CupertinoIcons.wrench);
  static const gear = AppIcon(Icons.settings_outlined, CupertinoIcons.gear);
  static const server = AppIcon(Icons.dns_outlined, CupertinoIcons.rectangle_stack);
  static const sliders = AppIcon(Icons.tune_rounded, CupertinoIcons.slider_horizontal_3);
  static const edit = AppIcon(Icons.edit_outlined, CupertinoIcons.pencil);
  static const lock = AppIcon(Icons.lock_outline_rounded, CupertinoIcons.lock);
  static const pulse = AppIcon(Icons.monitor_heart_outlined, CupertinoIcons.waveform_path_ecg);
  static const chat = AppIcon(Icons.chat_bubble_outline_rounded, CupertinoIcons.chat_bubble);
  static const checked = AppIcon(Icons.check_box_outlined, CupertinoIcons.checkmark_square);
  static const sidebar = AppIcon(Icons.view_sidebar_outlined, CupertinoIcons.sidebar_left);
  static const dice = AppIcon(Icons.casino_outlined, CupertinoIcons.shuffle);
  static const help = AppIcon(Icons.help_outline_rounded, CupertinoIcons.question_circle);
  static const star = AppIcon(Icons.star_outline_rounded, CupertinoIcons.star);
  static const leave = AppIcon(Icons.logout_rounded, CupertinoIcons.square_arrow_right);
  static const laptop = AppIcon(Icons.laptop_mac_rounded, CupertinoIcons.device_laptop);
}
