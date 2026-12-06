using System.Text.Json.Nodes;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Devices.Enumeration;

namespace Chirp;

public sealed partial class MainPage
{
    private sealed class DiagnosticsPanel
    {
        private readonly MainPage page;
        private string T(string zh, string en) => page.T(zh, en);
        internal StackPanel View { get; }

        private readonly TextBlock status = Heading("", 18), room = Secondary("");
        private readonly Border banner;
        private readonly ContentControl ribbon = new() { Style = Design("DiagnosticsRibbon"), Width = 112, Height = 48 };
        private readonly SelectorBar tabs = new();
        private readonly SelectorBarItem audioTab, tracksTab, accountTab;
        private readonly Grid pages = new();
        private readonly DiagnosticBadge microphone = new(), playback = new(), stream = new();
        private readonly DiagnosticRows input = new(), output = new(), admission = new();
        private readonly DiagnosticBadge login = new(), certificate = new();
        private readonly TextBlock loginDate = Text(""), certificateDate = Text("");
        private readonly TextBlock permissionHint = Secondary(""), roomHint = Secondary("");
        private readonly TextBlock roomSync = Secondary("", 12), accountSync = Secondary("", 12);
        private readonly TextBlock uploading = Text("0", 21), paused = Text("0", 21), pending = Text("0", 21);
        private readonly Border transfers;
        private readonly StackPanel peers = new() { Spacing = 8 };
        private readonly TextBlock peerHint = Secondary("");
        private readonly StackPanel emptyTracks;
        private readonly TextBlock emptyReason = Secondary("");
        private readonly Dictionary<string, PeerDiagnostics> peerViews = new();
        private long nextDevices, nextTracks;
        private string lastGroup = "";
        private bool suspended;

        internal DiagnosticsPanel(MainPage page)
        {
            this.page = page;
            var summary = Stack(status, room);
            summary.Spacing = 2;
            room.MaxLines = 1;
            room.TextTrimming = TextTrimming.CharacterEllipsis;
            banner = new Border { Style = Design("DiagnosticsSummary"), Child = Line(summary, trailing: ribbon) };
            AutomationProperties.SetName(tabs, T("诊断栏目", "Diagnostic sections"));

            permissionHint.Style = Design("DiagnosticsWarning");
            audioTab = AddTab("Audio", T("本机音频", "Audio"), Stack(
                Card(Section("\uE720", T("麦克风", "Microphone"), microphone.View), input.View, permissionHint),
                Card(Section("\uE767", T("收听", "Playback"), playback.View), output.View),
                Note("\uE72E", T("音频设备和接收音轨的详情仅在本机显示。",
                    "Audio device and incoming track details stay on this PC."))));

            var emptyIcon = IconTile("\uE716");
            emptyIcon.HorizontalAlignment = HorizontalAlignment.Center;
            var emptyTitle = Heading(T("暂无成员音轨", "No incoming tracks"), 16);
            emptyTitle.TextAlignment = emptyReason.TextAlignment = TextAlignment.Center;
            emptyTracks = Stack(emptyIcon, emptyTitle, emptyReason);
            emptyTracks.Margin = new Thickness(12, 32, 12, 0);
            tracksTab = AddTab("Tracks", T("成员音轨", "Tracks"), Stack(emptyTracks, peerHint, peers));

            var counts = new Grid { ColumnSpacing = 8 };
            void Count(TextBlock value, string caption)
            {
                var label = Secondary(caption);
                value.TextAlignment = label.TextAlignment = TextAlignment.Center;
                value.FontWeight = FontWeights.SemiBold;
                var column = Stack(value, label);
                column.Spacing = 2;
                Grid.SetColumn(column, counts.ColumnDefinitions.Count);
                counts.ColumnDefinitions.Add(new ColumnDefinition());
                counts.Children.Add(column);
            }
            Count(uploading, T("上传中", "Uploading"));
            Count(paused, T("已暂停", "Paused"));
            Count(pending, T("待回执", "Awaiting receipt"));
            transfers = Card(Section("\uE723", T("附件传输", "File transfers"), stream.View), counts);
            AddTab("Connection", T("房间连接", "Room"), Stack(
                Card(Section("\uE839", T("房间连接", "Room connection")), roomHint, admission.View),
                transfers, roomSync));
            accountTab = AddTab("Account", T("账号", "Account"), Stack(
                Card(Section("\uE77B", T("登录凭据", "Sign-in"), login.View), loginDate,
                    Secondary(T("请在到期前重新登录。", "Sign in again before expiry."), 12)),
                Card(Section("\uE772", T("设备证书", "Device certificate"), certificate.View), certificateDate,
                    Secondary(T("证书即将到期时，请在「管理设备」中检查并安排重新登记。",
                        "Check Manage devices and plan to register again before the certificate expires."), 12)),
                accountSync));

            View = Stack(banner, tabs, pages);
            View.Spacing = 8;
            tabs.SelectedItem = audioTab;
            tabs.SelectionChanged += (_, _) =>
            {
                for (var i = 0; i < tabs.Items.Count; i++)
                    pages.Children[i].Visibility = Visible(tabs.Items[i] == tabs.SelectedItem);
                nextDevices = nextTracks = 0;
                Update();
            };
        }

        private static Grid Section(string glyph, string title, Border? badge = null)
        {
            var icon = Glyph(glyph, 17);
            icon.Style = Design("ChirpBrandIcon");
            return Line(Heading(title, 16), icon, badge);
        }

        private static Grid Note(string glyph, string message) => Line(Secondary(message, 12), Glyph(glyph, 13));

        private SelectorBarItem AddTab(string id, string title, StackPanel content)
        {
            var tab = new SelectorBarItem { Text = title };
            AutomationProperties.SetAutomationId(tab, "Diagnostics" + id);
            tabs.Items.Add(tab);
            pages.Children.Add(new ScrollViewer
            {
                Content = content, Padding = new Thickness(0, 2, 12, 2), Margin = new Thickness(0, 0, -12, 0),
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Visibility = Visible(pages.Children.Count == 0)
            });
            return tab;
        }

        internal void Resize(object sender, SizeChangedEventArgs args) => Fit();

        internal void Fit()
        {
            // Keep the summary, tabs and Close button stationary as the selected section changes.
            View.Width = Math.Clamp(page.ActualWidth - 88, 240, 488);
            var shortWindow = page.ActualHeight < 490;
            pages.Height = Math.Clamp(page.ActualHeight - (shortWindow ? 290 : 330), 110, 300);
            banner.Padding = shortWindow ? new Thickness(12, 5, 12, 5) : new Thickness(16, 12, 16, 12);
            room.Visibility = Visible(!shortWindow);
            ribbon.Visibility = Visible(!shortWindow && View.Width >= 390);
        }

        internal void Update()
        {
            var tick = AudioService.Now;
            var permitted = !routeSuspended && call.Bool("ready") && audio.Permitted(ownEntry, call.Str("group"));
            status.Text = call is null ? T("未加入房间", "Outside a room") :
                call.Bool("ready") && !permitted && !routeSuspended ?
                    T("等待有效媒体许可", "Waiting for a valid media lease") : page.CallStatus();
            var name = directory.List("rooms").FirstOrDefault(r => r.Str("room_id") == call.Str("room")).Str("display_name");
            var subtitle = call is null ? T("可在入房前检查音频设备和权限。", "Check audio devices and access before joining.") :
                name.Length > 0 ? name : T("当前通话", "Current call");
            if (room.Text != subtitle)
            {
                room.Text = subtitle;
                ToolTipService.SetToolTip(room, subtitle);
            }

            var group = permitted ? ownEntry + "/" + call.Str("group") : "";
            if (group != lastGroup)
            {
                peers.Children.Clear();
                peerViews.Clear();
                lastGroup = group;
                nextTracks = 0;
            }
            if (tabs.SelectedItem == audioTab) UpdateAudio(tick, permitted);
            else if (tabs.SelectedItem == tracksTab) UpdateTracks(tick, permitted);
            else UpdateConnection(tick, permitted);
        }

        private void UpdateAudio(long tick, bool permitted)
        {
            var capturing = permitted && !call.Bool("muted") && audio.HasInput;
            microphone.Set(call is null ? T("未通话", "No call") : call.Bool("muted") ? T("已静音", "Muted") :
                capturing ? T("采集中", "Capturing") : T("未采集", "Idle"), active: capturing);
            var listening = !routeSuspended && audio.Listen && audio.HasOutput;
            playback.Set(!audio.Listen ? T("已暂停", "Paused") : listening ? T("输出已打开", "Output open") :
                T("输出空闲", "Idle"), active: listening);

            if (tick < nextDevices && suspended == routeSuspended) return;
            suspended = routeSuspended;
            nextDevices = tick + 4000;
            var access = MicrophoneAccess();
            var permission = access switch
            {
                DeviceAccessStatus.Allowed => T("已允许", "Allowed"),
                DeviceAccessStatus.DeniedBySystem => T("系统已阻止", "Blocked by Windows"),
                DeviceAccessStatus.DeniedByUser => T("用户未允许", "Denied by user"),
                _ => page.UnknownValue
            };
            input.Set([(T("输入设备", "Input device"), page.EndpointName(true)), (T("麦克风权限", "Microphone access"), permission)]);
            output.Set([(T("输出设备", "Output device"), page.EndpointName(false))]);
            permissionHint.Visibility = Visible(access is DeviceAccessStatus.DeniedBySystem or DeviceAccessStatus.DeniedByUser);
            permissionHint.Text = T("请在 Windows「设置 → 隐私和安全性 → 麦克风」中检查桌面应用的访问权限。",
                "Check desktop app access in Windows Settings → Privacy & security → Microphone.");
        }

        private void UpdateConnection(long tick, bool permitted)
        {
            var state = page.feedbackState;
            var now = state.Now(tick);
            bool Known(long end) => now > 0 && end is > 0 and <= 253402300799;
            string Date(long end) => DateTimeOffset.FromUnixTimeSeconds(end).ToLocalTime().ToString("g", page.DisplayCulture);
            string Remaining(long end)
            {
                var left = page.TimeLeft(end - now);
                return end <= now ? left : T($"剩余 {left}", $"{left} left");
            }
            var stale = page.diagnosticsUnavailable || state.Observed == 0 || tick - state.Observed > 35000;
            var age = Math.Max(0, tick - state.Observed) / 1000;
            var account = tabs.SelectedItem == accountTab;
            var sync = account ? accountSync : roomSync;
            sync.Style = Design(stale ? "DiagnosticsWarning" : "ChirpSecondary");
            sync.Text = stale ? T("等待服务器同步，已有时间仅供参考。", "Waiting for the server. Saved times are estimates.") :
                age == 0 ? T("服务器状态刚刚更新", "Server status updated just now") :
                T($"服务器状态更新于 {age} 秒前", $"Server status updated {age}s ago");
            if (account)
            {
                void Expiry(long end, TextBlock date, DiagnosticBadge badge)
                {
                    badge.View.Visibility = Visible(Known(end));
                    if (!Known(end))
                    {
                        date.Text = T("到期时间未知", "Expiry unknown");
                        return;
                    }
                    var local = Date(end);
                    date.Text = T($"有效至 {local}", $"Expires {local}");
                    badge.Set(Remaining(end), warning: end <= now);
                }
                Expiry(state.LoginExpiry, loginDate, login);
                Expiry(state.DeviceExpiry, certificateDate, certificate);
                return;
            }

            var a = stale || call is null ? null : state.CurrentAdmission(onlineLogin, ownEntry, call.Str("room"), tick);
            roomHint.Visibility = Visible(a is null);
            roomHint.Text = call is null ? T("入房后可查看入房有效期、换钥计划和附件传输状态。",
                "Join a room to see admission expiry, key rotation and file transfers.") :
                T("暂时没有与本次入房匹配的服务器状态。", "No server status is available for this room session yet.");
            admission.View.Visibility = Visible(call is not null);
            transfers.Visibility = Visible(a is not null);
            if (call is null) return;

            var info = call["information"];
            var rotation = permitted && !call.Bool("informationUnavailable")
                ? RoomClock.Remaining(call.Num("informationObservedAt"), tick, info.Num("server_time_ms"), info.Num("next_rotation_at_ms")) : null;
            var plan = rotation is { } seconds ? (seconds > 0 ? page.TimeLeft(seconds) : T("等待更新", "Awaiting update")) : page.UnknownValue;
            var end = a.Num("admission_expires_at");
            admission.Set([(T("入房有效至", "Admission expires"), Known(end) ? Date(end) + "\n" + Remaining(end) : page.UnknownValue),
                (T("距计划换钥", "Next key rotation"), plan)]);
            if (a is null) return;
            var connection = a.Str("attachment_stream");
            stream.Set(connection switch
            {
                "connected" => T("在线", "Connected"),
                "grace" => T("短暂断开，仍在宽限期", "Disconnected, within grace period"),
                "disconnected" => T("已断开", "Disconnected"),
                "unavailable" => T("不可用", "Unavailable"),
                _ => page.UnknownValue
            }, active: connection == "connected", warning: connection is "grace" or "disconnected" or "unavailable");
            uploading.Text = a.Num("uploads").ToString();
            paused.Text = a.Num("paused_uploads").ToString();
            pending.Text = a.Num("pending_downloads").ToString();
        }

        private void UpdateTracks(long tick, bool permitted)
        {
            if (tick < nextTracks) return;
            nextTracks = tick + 4000;
            var others = call.List("peers").Where(p => p.Str("id") != ownEntry).ToArray();
            var empty = !permitted || others.Length == 0;
            emptyTracks.Visibility = Visible(empty);
            peerHint.Visibility = peers.Visibility = Visible(!empty);
            emptyReason.Text = call is null ? T("加入房间后，可在这里查看其他成员的音轨。", "Join a room to inspect incoming audio from other members.") :
                !permitted ? T("通话恢复后将显示接收音轨。", "Incoming tracks will appear when the call is ready.") :
                T("其他成员加入后，可在这里查看他们的音轨。", "Tracks will appear when other members join.");
            peerHint.Text = T("展开成员可查看本机接收情况。对方静音时，数据可能暂时不变。",
                "Expand a member to see incoming audio. Readings may stay unchanged while they are muted.");
            if (!permitted) return;

            var ids = others.Select(p => p.Str("id")).ToHashSet();
            foreach (var id in peerViews.Keys.Where(id => !ids.Contains(id)).ToArray())
            {
                peers.Children.Remove(peerViews[id].View);
                peerViews.Remove(id);
            }
            foreach (var peer in others)
            {
                var id = peer.Str("id");
                if (!peerViews.TryGetValue(id, out var item))
                {
                    item = new PeerDiagnostics(page, others.Length == 1);
                    peerViews.Add(id, item);
                    peers.Children.Add(item.View);
                }
                item.Update(peer);
            }
        }
    }

    private sealed class DiagnosticBadge
    {
        private readonly TextBlock label = Text("", 12);
        private (string Text, bool Active, bool Warning) current;
        internal Border View { get; } = new()
        {
            Padding = new Thickness(9, 3, 9, 3), CornerRadius = new CornerRadius(12),
            MaxWidth = 180, VerticalAlignment = VerticalAlignment.Center
        };

        internal void Set(string text, bool active = false, bool warning = false)
        {
            if (current == (text, active, warning)) return;
            current = (text, active, warning);
            View.Child ??= label;
            View.Style = Design(warning ? "DiagnosticsWarningSurface" : active ? "ChirpActiveInset" : "ChirpInset");
            label.Style = Design(warning ? "DiagnosticsWarning" : active ? "DiagnosticsActive" : "ChirpSecondary");
            label.Text = text;
        }
    }

    // Keep selectable values and expanded members in place while samples change.
    private sealed class DiagnosticRows
    {
        internal StackPanel View { get; } = new() { Spacing = 7 };
        private readonly List<(TextBlock Label, TextBlock Value)> rows = new();

        internal void Set(List<(string Label, string Value)> data)
        {
            if (rows.Count != data.Count)
            {
                rows.Clear();
                View.Children.Clear();
                foreach (var _ in data)
                {
                    if (rows.Count > 0) View.Children.Add(new Border { Style = Design("ChirpDivider") });
                    var label = Secondary("");
                    var value = Text("");
                    value.TextAlignment = TextAlignment.Right;
                    value.IsTextSelectionEnabled = true;
                    var line = Line(value, label);
                    line.ColumnDefinitions[0].Width = new GridLength(0.55, GridUnitType.Star);
                    View.Children.Add(line);
                    rows.Add((label, value));
                }
            }
            for (var i = 0; i < data.Count; i++)
            {
                if (rows[i].Label.Text != data[i].Label) rows[i].Label.Text = data[i].Label;
                if (rows[i].Value.Text != data[i].Value) rows[i].Value.Text = data[i].Value;
            }
        }
    }

    private sealed class PeerDiagnostics
    {
        private readonly MainPage page;
        private readonly ContentControl portrait = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock name = Heading("", 15), summary = Secondary("");
        private readonly StackPanel details = new() { Spacing = 10 };
        private readonly List<DiagnosticRows> tracks = new();
        private JsonNode?[] samples = [];
        internal Expander View { get; } = new()
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch
        };

        internal PeerDiagnostics(MainPage page, bool expanded)
        {
            this.page = page;
            var header = Stack(name, summary);
            header.Spacing = 3;
            header.Margin = new Thickness(0, 8, 0, 8);
            View.Header = Line(header, portrait);
            View.IsExpanded = expanded;
            View.Expanding += (_, _) => UpdateDetails();
            View.Content = details;
        }

        internal void Update(JsonNode? peer)
        {
            var id = peer.Str("id");
            var display = page.DisplayName(id, peer.Str("name"));
            if (portrait.Content is null || name.Text != display)
            {
                name.Text = display;
                portrait.Content = ProfilePicture(id, 36, display);
            }
            var diagnostic = peer?["diagnostic"];
            samples = diagnostic.List("tracks").ToArray();
            if (samples.Length == 0) samples = [diagnostic];
            var packets = peer.Num("packets").ToString("N0", page.DisplayCulture);
            var failed = samples.FirstOrDefault(t => t.Bool("subscriptionFailed") || t.Str("encryption") is "missingKey" or "decryptionFailed");
            var state = failed.Bool("subscriptionFailed") ? page.T("订阅失败", "Subscription failed") :
                failed is not null ? page.TrackEncryption(failed) :
                samples.Length > 1 ? page.T($"{samples.Length} 条音轨", $"{samples.Length} tracks") :
                samples[0].Bool("muted") ? page.T("已静音", "Muted") : page.TrackEncryption(samples[0]);
            summary.Style = Design(failed is not null ? "DiagnosticsWarning" : "ChirpSecondary");
            summary.Text = state + " · " + page.T($"已解密 {packets} 个语音包", $"{packets} packets decrypted");
            if (View.IsExpanded) UpdateDetails();
        }

        private void UpdateDetails()
        {
            if (tracks.Count != samples.Length)
            {
                tracks.Clear();
                details.Children.Clear();
                for (var i = 0; i < samples.Length; i++)
                {
                    if (samples.Length > 1) details.Children.Add(Heading(page.T($"音轨 {i + 1}", $"Track {i + 1}"), 14));
                    var rows = new DiagnosticRows();
                    tracks.Add(rows);
                    details.Children.Add(rows.View);
                }
            }
            for (var i = 0; i < samples.Length; i++) tracks[i].Set(page.TrackRows(samples[i]));
        }
    }
}
