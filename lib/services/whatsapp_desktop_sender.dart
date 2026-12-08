// lib/services/whatsapp_desktop_sender.dart
//
// Send a PDF to a WhatsApp number from a Windows desk with one click (user, 2026-12-03):
// the app saves the PDF, puts it on the clipboard as a FILE, opens the WhatsApp desktop
// app on that number's chat and pastes it — WhatsApp shows the document preview and the
// user only presses Send. Used for patient prescriptions and donation receipts.
//
// Safety: the paste (Ctrl+V) is sent ONLY when the WhatsApp window could be brought to
// the front; otherwise the user is told to press Ctrl+V. The greeting is pre-filled in the
// chat box; Enter is pressed (auto-send, after the user confirmed the person + number)
// ONLY once this PDF's preview is seen on screen — so a text never goes out alone. Without auto-send the user presses Send. When
// the record has no number (reports only), the branch's "WhatsApp number for reports"
// is used (Branches management › Helpline).

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../design/components/app_toast.dart';
import 'branch_records.dart';
import 'local_storage_service.dart';

enum WhatsAppSendResult {
  /// Auto-send: chat opened, PDF pasted and Send pressed by the app.
  sent,

  /// Chat opened and the PDF pasted: the user presses Send.
  pasted,

  /// Chat opened, but the WhatsApp window could not be brought forward to paste.
  chatOpened,

  /// The WhatsApp desktop app is not installed / did not open (WhatsApp Web was opened).
  webOpened,

  /// Not Windows (callers use the system share sheet).
  notWindows,
}

class WhatsAppDesktopSender {
  WhatsAppDesktopSender._();

  /// Branch setting key for the fallback number.
  static const String branchFieldKey = 'whatsappReportPhone';

  /// Pakistani number in WhatsApp form (92XXXXXXXXXX), or null.
  static String? normalizePhone(String? raw) {
    var p = (raw ?? '').replaceAll(RegExp(r'\D'), '');
    if (p.isEmpty) return null;
    if (p.startsWith('00')) p = p.substring(2);
    if (p.startsWith('0')) p = '92${p.substring(1)}';
    if (p.length == 10 && p.startsWith('3')) p = '92$p';
    return p.length >= 11 ? p : null;
  }

  /// The branch's "WhatsApp number for reports" (Branches management), or null.
  static String? branchReportPhone(String? branchId) {
    final id = (branchId ?? '').trim();
    if (id.isEmpty || !Hive.isBoxOpen(LocalStorageService.branchesBox)) return null;
    // One record per branch (BranchRecords), the record the contacts dialog saves into.
    return normalizePhone(BranchRecords.get(id)?[branchFieldKey]?.toString());
  }

  /// Opens the chat (record number, else the branch number, else the chat list) with the
  /// PDF attached, ready for the user to press Send. Shows a short notice with the result.
  static Future<WhatsAppSendResult> sendPdf({
    required Uint8List bytes,
    required String fileName,
    String? phone,
    String? branchId,
    String text = '',

    /// Also press Send (user, 2026-12-03). Only for a number the user has just confirmed
    /// (see `WhatsAppSendConfirm`); requires [phone] — no branch fallback, no chat list.
    bool autoSend = false,
  }) async {
    if (kIsWeb || !Platform.isWindows) return WhatsAppSendResult.notWindows;
    final number = autoSend ? normalizePhone(phone) : (normalizePhone(phone) ?? branchReportPhone(branchId));
    if (autoSend && number == null) {
      AppToast.show(message: 'No valid phone number — nothing was sent.', kind: GToastKind.error);
      return WhatsAppSendResult.chatOpened;
    }
    // A time stamp makes the name unique, so the script can tell THIS PDF's preview apart
    // from older copies already in the chat.
    final stem = _safeFileName(fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''));
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name = '$stem ${two(now.hour)}${two(now.minute)}${two(now.second)}.pdf';
    final file = await _save(bytes, name);

    final query = <String>[
      if (number != null) 'phone=$number',
      if (text.isNotEmpty) 'text=${Uri.encodeComponent(text)}',
    ].join('&');
    // The greeting is pre-filled in the chat box, so it is there even when the user has to
    // paste the PDF by hand. Enter is pressed only once the PDF preview is seen (2026-12-03:
    // an early Enter sent the text alone).
    final appUri = 'whatsapp://send${query.isEmpty ? '' : '?$query'}';

    AppToast.show(
      message: number == null ? 'Opening WhatsApp — choose the chat…' : 'Opening WhatsApp chat for +$number…',
      kind: GToastKind.info,
      duration: const Duration(seconds: 3),
    );

    final outcome = await _clipboardOpenPaste(file.path, appUri, autoSend: autoSend, hint: greetingHint(text));
    switch (outcome) {
      case 'SENT':
        AppToast.show(
          message: 'Sent to +$number on WhatsApp. Check the chat to see it delivered.',
          kind: GToastKind.success,
          duration: const Duration(seconds: 6),
        );
        return WhatsAppSendResult.sent;
      case 'PASTED':
        AppToast.show(
          message: number == null
              ? 'PDF attached in WhatsApp — pick the chat if needed, then press Send.'
              : 'PDF attached in WhatsApp — press Send.',
          kind: GToastKind.success,
          duration: const Duration(seconds: 6),
        );
        return WhatsAppSendResult.pasted;
      case 'NOPREVIEW':
        AppToast.show(
          message: 'Almost done — look at the WhatsApp chat.\n'
              '• PDF already there: press Enter to send it.\n'
              '• PDF not there: click in the chat, press Ctrl+V (the PDF is copied), then Enter.\n'
              'If the message text is still in the box afterwards, press Enter again.',
          kind: GToastKind.warning,
          duration: const Duration(seconds: 20),
        );
        return WhatsAppSendResult.chatOpened;
      case 'NOWINDOW':
        AppToast.show(
          message: 'WhatsApp opened. Press Ctrl+V in the chat to attach the PDF, then press Send.',
          kind: GToastKind.warning,
          duration: const Duration(seconds: 8),
        );
        return WhatsAppSendResult.chatOpened;
      default:
        // No desktop app: WhatsApp Web, and show the file so it can be dragged in.
        final web = 'https://web.whatsapp.com/send${query.isEmpty ? '' : '?$query'}';
        try {
          await launchUrl(Uri.parse(web), mode: LaunchMode.externalApplication);
        } catch (e) {
          debugPrint('[WhatsAppSender] web open failed: $e');
        }
        try {
          await Process.run('explorer.exe', ['/select,', file.path.replaceAll('/', r'\')]);
        } catch (e, st) { logQuiet(e, st, 'whatsapp_desktop_sender#1'); }
        AppToast.show(
          message: 'WhatsApp app not found — WhatsApp Web opened. The PDF is copied: press Ctrl+V in the chat (or drag the file in), then Send.',
          kind: GToastKind.warning,
          duration: const Duration(seconds: 10),
        );
        return WhatsAppSendResult.webOpened;
    }
  }

  // Also drops [ ] ` ' so the name is safe in the script's -like pattern.
  static String _safeFileName(String n) => n.replaceAll(RegExp(r'''[\\/:*?"<>|\[\]`']'''), '_');

  static Future<File> _save(Uint8List bytes, String name) async {
    Directory base;
    try {
      base = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    } catch (_) {
      base = await getTemporaryDirectory();
    }
    final dir = Directory('${base.path}${Platform.pathSeparator}GMWF_WhatsApp');
    if (!dir.existsSync()) await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// A plain-letter piece of the greeting's first line (8–20 characters), used to tell
  /// that the chat with the pre-filled greeting has opened. Empty when there is none
  /// (Urdu-only greeting, no text): the script then waits the fixed time.
  @visibleForTesting
  static String greetingHint(String text) {
    final first = text.split('\n').first;
    final m = RegExp(r'[A-Za-z0-9][A-Za-z0-9 ,.]{7,}').firstMatch(first);
    if (m == null) return '';
    final s = m.group(0)!.trim();
    return s.length > 20 ? s.substring(0, 20).trim() : s;
  }

  /// One PowerShell (STA, for the clipboard): file on the clipboard, open the chat (greeting
  /// pre-filled), wait for the WhatsApp window, paste, then CHECK that WhatsApp shows this
  /// PDF's preview (its file name appears in the window, read through Windows UI
  /// Automation). Only then, with [autoSend], Enter. Prints SENT / PASTED / NOPREVIEW /
  /// NOWINDOW / NOAPP.
  ///
  /// The user is never left guessing (user, 2026-12-03: the silent seconds after WhatsApp
  /// opened made people panic): a small always-on-top note says what is happening from the
  /// first moment to the end, and when the paste could not be done it shows the keys to
  /// press (the app's own toast is hidden behind WhatsApp at that point).
  ///
  /// Waiting: with a [hint] (a piece of the greeting) the paste goes as soon as the chat's
  /// message box holds the greeting, instead of always waiting 2.5 / 5 s. Not used when a
  /// message box already held it BEFORE the chat was opened (a leftover draft in another
  /// chat must never be taken for the new chat) — then, and when the box cannot be read,
  /// the fixed wait applies as before.
  @visibleForTesting
  static String buildScript(String path, String appUri, {bool autoSend = false, String hint = ''}) {
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    final fileOnly = path.split(RegExp(r'[\\/]')).last;
    final stem = fileOnly.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    return [
      r"$ErrorActionPreference = 'Stop'",
      'Add-Type -AssemblyName System.Windows.Forms',
      'Add-Type -AssemblyName System.Drawing',
      // The note (shown before WhatsApp opens, so WhatsApp gets the keyboard afterwards).
      r'$note = $null; $lbl = $null',
      // Keeps the note above every window, also after the user switches app or tab, without
      // taking the keyboard (SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE on HWND_TOPMOST).
      r'''try { Add-Type -Namespace GmwfNote -Name W -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetWindowPos(System.IntPtr h, System.IntPtr after, int x, int y, int cx, int cy, uint flags);' } catch {}''',
      r'function KeepTop { try { if ($script:note -and -not $script:note.IsDisposed) { [void][GmwfNote.W]::SetWindowPos($script:note.Handle, [System.IntPtr](-1), 0, 0, 0, 0, 0x13) } } catch {} }',
      r'function Pump { KeepTop; try { [System.Windows.Forms.Application]::DoEvents() } catch {} }',
      r'function Nap($ms) { $end = (Get-Date).AddMilliseconds($ms); while ((Get-Date) -lt $end) { Pump; Start-Sleep -Milliseconds 40 } }',
      r'function Say($t, $warn) { try { $script:lbl.Text = $t; if ($warn) { $script:note.BackColor = [System.Drawing.Color]::FromArgb(122, 84, 10); $script:stp.Text = "Action needed" }; Pump } catch {} }',
      r'function Step($n) { try { $script:stp.Text = "Step $n of 3"; Pump } catch {} }',
      r'function Done($r, $hold) { if ($hold -gt 0) { Nap $hold }; try { $script:note.Close() } catch {}; Write-Output $r; exit }',
      // The note: a rounded GMWF card (emerald, gold edge) at the top centre of the screen.
      r'$stp = $null',
      r'try { $W = 560; $H = 92; $note = New-Object System.Windows.Forms.Form; $note.FormBorderStyle = "None"; $note.TopMost = $true; $note.ShowInTaskbar = $false; $note.StartPosition = "Manual"; $note.Size = New-Object System.Drawing.Size($W, $H); $wa0 = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea; $note.Location = New-Object System.Drawing.Point([int]($wa0.Left + ($wa0.Width - $W) / 2), ($wa0.Top + 16)); $note.BackColor = [System.Drawing.Color]::FromArgb(17, 77, 55); $gp = New-Object System.Drawing.Drawing2D.GraphicsPath; $r = 18; $gp.AddArc(0, 0, $r, $r, 180, 90); $gp.AddArc($W - $r, 0, $r, $r, 270, 90); $gp.AddArc($W - $r, $H - $r, $r, $r, 0, 90); $gp.AddArc(0, $H - $r, $r, $r, 90, 90); $gp.CloseFigure(); $note.Region = New-Object System.Drawing.Region($gp); $edge = New-Object System.Windows.Forms.Panel; $edge.BackColor = [System.Drawing.Color]::FromArgb(201, 162, 39); $edge.Dock = "Left"; $edge.Width = 7; $ttl = New-Object System.Windows.Forms.Label; $ttl.AutoSize = $false; $ttl.Location = New-Object System.Drawing.Point(24, 12); $ttl.Size = New-Object System.Drawing.Size(300, 20); $ttl.ForeColor = [System.Drawing.Color]::FromArgb(201, 226, 212); $ttl.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold); $ttl.Text = "GMWF  -  sending on WhatsApp"; $stp = New-Object System.Windows.Forms.Label; $stp.AutoSize = $false; $stp.TextAlign = "MiddleRight"; $stp.Location = New-Object System.Drawing.Point(($W - 190), 12); $stp.Size = New-Object System.Drawing.Size(170, 20); $stp.ForeColor = [System.Drawing.Color]::FromArgb(233, 205, 120); $stp.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold); $stp.Text = "Step 1 of 3"; $lbl = New-Object System.Windows.Forms.Label; $lbl.AutoSize = $false; $lbl.Location = New-Object System.Drawing.Point(24, 34); $lbl.Size = New-Object System.Drawing.Size(($W - 44), 50); $lbl.ForeColor = [System.Drawing.Color]::White; $lbl.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 12); $lbl.Text = "Opening the WhatsApp chat..."; $note.Controls.Add($lbl); $note.Controls.Add($stp); $note.Controls.Add($ttl); $note.Controls.Add($edge); $note.Show(); Pump } catch {}',
      // Loaded AFTER the note is on screen (it takes a moment; the note showed late).
      'Add-Type -AssemblyName UIAutomationClient',
      'Add-Type -AssemblyName UIAutomationTypes',
      r'Pump',
      // Does a WhatsApp message box hold the greeting?
      r'function BoxHas($h, $p) { try { $r = [System.Windows.Automation.AutomationElement]::FromHandle($h); $c = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit); foreach ($e in $r.FindAll([System.Windows.Automation.TreeScope]::Descendants, $c)) { $t = ""; try { $t = $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch {}; if (-not $t) { try { $t = $e.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(400) } catch {} }; if ($t -like $p) { return $true } } } catch {}; return $false }',
      '\$hint = ${q(hint.isEmpty ? '' : '*$hint*')}',
      r'$files = New-Object System.Collections.Specialized.StringCollection',
      '[void]\$files.Add(${q(path)})',
      r'[System.Windows.Forms.Clipboard]::SetFileDropList($files)',
      r'$old = Get-Process | Where-Object { $_.ProcessName -like "WhatsApp*" -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1',
      r'$was = $null -ne $old',
      r'$stale = $false; if ($was -and $hint) { $stale = BoxHas $old.MainWindowHandle $hint }',
      'try { Start-Process ${q(appUri)} } catch { Done "NOAPP" 0 }',
      r'$ws = New-Object -ComObject WScript.Shell',
      r'$ok = $false',
      // Find the WhatsApp desktop APP by its process (never a browser tab titled "WhatsApp").
      r'$wa = $null',
      r'for ($i = 0; $i -lt 50; $i++) { Nap 200; $wa = Get-Process | Where-Object { $_.ProcessName -like "WhatsApp*" -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1; if ($wa -and $ws.AppActivate($wa.Id)) { $ok = $true; break } }',
      r'if (-not $ok) { Done "NOWINDOW" 0 }',
      // The note says what is really happening at each moment (user, 2026-12-07: it fell
      // behind the real work): the chat is still opening here; "Attaching" only at Ctrl+V.
      r'Say "Opening the chat - please wait, do not click or type" $false',
      // Let the chat open: until its message box holds the greeting, else the fixed time
      // (longer when WhatsApp was just started).
      r'$max = 5000; if ($was) { $max = 2500 }',
      r'$t0 = Get-Date; $ready = $false',
      r'while (((Get-Date) - $t0).TotalMilliseconds -lt $max) { if ($hint -and -not $stale -and (BoxHas $wa.MainWindowHandle $hint)) { $ready = $true; break }; Nap 200 }',
      r'if ($ready) { Nap 350 }',
      r'if (-not $ws.AppActivate($wa.Id)) { Say "Click in the WhatsApp chat and press Ctrl+V, then Enter" $true; Done "NOWINDOW" 7000 }',
      // Put the keyboard in the chat's message box first (the paste went nowhere when
      // focus was elsewhere in the window): the last text box whose name mentions
      // "message", else the last text box.
      r'try { $root = [System.Windows.Automation.AutomationElement]::FromHandle($wa.MainWindowHandle); $ec = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit); $eds = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $ec)); $box = @($eds | Where-Object { $_.Current.Name -like "*message*" }) | Select-Object -Last 1; if (-not $box) { $box = $eds | Select-Object -Last 1 }; if ($box) { $box.SetFocus(); Nap 250 } } catch {}',
      r'if (-not $ws.AppActivate($wa.Id)) { Say "Click in the WhatsApp chat and press Ctrl+V, then Enter" $true; Done "NOWINDOW" 7000 }',
      r'Step 2; Say "Attaching the PDF - please wait, do not click or type" $false',
      r'[System.Windows.Forms.SendKeys]::SendWait("^v")',
      // Wait until this PDF's preview is on screen: at most 6 s by the CLOCK. It used to be
      // 32 rounds of a full window scan (each can take seconds), so the note stayed on
      // "Attaching" long after the PDF was in the chat.
      '\$pat = ${q('*$stem*')}',
      r'$seen = $false; $t1 = Get-Date',
      r'Nap 300',
      r'while (((Get-Date) - $t1).TotalMilliseconds -lt 6000) { try { $root = [System.Windows.Automation.AutomationElement]::FromHandle($wa.MainWindowHandle); $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition); $k = 0; foreach ($e in $all) { if ($e.Current.Name -like $pat) { $seen = $true; break }; $k++; if ($k % 40 -eq 0) { Pump } } } catch {}; if ($seen) { break }; Nap 200 }',
      // Not seen: the PDF may well be in the chat already (the check could not read it), so
      // never tell the user to paste it blindly (that attached it twice).
      r'if (-not $seen) { Say "Check the WhatsApp chat: PDF there? Press Enter. Not there? Ctrl+V, then Enter." $true; Done "NOPREVIEW" 8000 }',
      if (!autoSend) r'Say "PDF attached - press Send in WhatsApp" $false; Done "PASTED" 2500',
      // Auto-send: Enter sends the PDF. If WhatsApp left the pre-filled text in the box,
      // a second Enter sends it; on an empty box Enter does nothing.
      if (autoSend)
        r'if ($ws.AppActivate($wa.Id)) { Step 3; Say "Sending..." $false; [System.Windows.Forms.SendKeys]::SendWait("{ENTER}"); Nap 1500; if ($ws.AppActivate($wa.Id)) { [System.Windows.Forms.SendKeys]::SendWait("{ENTER}") }; Say "Sent on WhatsApp" $false; Done "SENT" 1500 } else { Say "PDF attached - press Send in WhatsApp" $false; Done "PASTED" 2500 }',
    ].join('; ');
  }
  static Future<String> _clipboardOpenPaste(String path, String appUri, {bool autoSend = false, String hint = ''}) async {
    try {
      final res = await Process.run(
        'powershell',
        [
          '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-Command',
          buildScript(path, appUri, autoSend: autoSend, hint: hint),
        ],
      ).timeout(const Duration(seconds: 60));
      final out = res.stdout.toString();
      if (out.contains('SENT')) return 'SENT';
      if (out.contains('NOPREVIEW')) return 'NOPREVIEW';
      if (out.contains('PASTED')) return 'PASTED';
      if (out.contains('NOWINDOW')) return 'NOWINDOW';
      if (out.contains('NOAPP')) return 'NOAPP';
      debugPrint('[WhatsAppSender] unexpected result: $out ${res.stderr}');
      return 'NOAPP';
    } catch (e) {
      debugPrint('[WhatsAppSender] failed: $e');
      return 'NOAPP';
    }
  }
}
