using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private static ComboBox Choice(string header, string[] options, int index)
    {
        var box = new ComboBox
        {
            Header = header, ItemsSource = options, HorizontalAlignment = HorizontalAlignment.Stretch, MaxDropDownHeight = 300
        };
        box.SelectedIndex = Math.Clamp(index, 0, options.Length - 1);
        return box;
    }
    private ToggleSwitch Switch(string text, bool on)
    {
        var control = new ToggleSwitch
        {
            Header = text, OnContent = T("开", "On"), OffContent = T("关", "Off"), IsOn = on
        };
        Label(control, text);
        return control;
    }
    private static Grid Range(string title, int value, Action<int> update, out Slider slider, int step,
        string suffix = "%", int min = 0, int max = 200, string? valueId = null, Func<int, string>? describe = null)
    {
        slider = new Slider { Minimum = min, Maximum = max, StepFrequency = step, SmallChange = step, Value = value };
        Label(slider, title);
        var count = Text("", 13, "ChirpAccent");
        if (valueId != null) Identify(count, valueId);
        var badge = new Border { Style = Design("ChirpPill"), Child = count };
        void ShowValue(int raw)
        {
            var precise = raw + suffix;
            count.Text = describe?.Invoke(raw) ?? precise;
            if (describe != null) ToolTipService.SetToolTip(badge, precise);
        }
        ShowValue(value);
        var row = Line(Heading(title, 15), trailing: badge);
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.Children.Add(row);
        Grid.SetRow(slider, 1);
        grid.Children.Add(slider);
        slider.ValueChanged += (_, e) =>
        {
            var next = (int)Math.Round(e.NewValue);
            ShowValue(next);
            update(next);
        };
        return grid;
    }

    private static Grid SliderScale(string left, string middle, string right)
    {
        var scale = new Grid { Margin = new Thickness(3, -6, 3, 5), IsHitTestVisible = false };
        foreach (var (value, alignment) in new[] { (left, HorizontalAlignment.Left), (middle, HorizontalAlignment.Center), (right, HorizontalAlignment.Right) })
        {
            if (value == "") continue;
            var point = Secondary(value, 12);
            point.HorizontalAlignment = alignment;
            scale.Children.Add(point);
        }
        return scale;
    }

    private StackPanel Volume(string id, string title, int value, Action<int> update, Func<int, string> hint)
    {
        var range = Range(title, value, update, out var slider, 1);
        Identify(slider, id);
        slider.LargeChange = 10;
        var reset = Identify(QuietButton(T("恢复 100%", "Reset to 100%"), () =>
        {
            slider.Value = 100;
            return Task.CompletedTask;
        }, "\uE777"), "Reset" + id);
        Label(reset, T($"将{title}恢复为 100%", $"Reset {title} to 100%"));
        reset.Padding = new Thickness(6, 3, 6, 3);
        reset.MinHeight = 30;
        var help = Secondary("");
        void Describe()
        {
            reset.IsEnabled = slider.Value != 100;
            reset.Style = Design(slider.Value == 0 ? "ChirpPrimary" : "ChirpSecurityAction");
            help.Text = hint((int)slider.Value);
            AutomationProperties.SetHelpText(slider, help.Text);
        }
        Describe();
        slider.ValueChanged += (_, _) => Describe();
        var scale = SliderScale("0%", T("原音 100%", "Original 100%"), "200%");
        var section = Stack(range, scale, Line(help, trailing: reset));
        section.Spacing = 0;
        return section;
    }

    private void SetPresenceSounds(bool enabled)
    {
        DesktopStorage.Set("sounds", enabled ? 1 : 0);
        if (enabled) return;
        StopPresence();
        NotifyPresence();
    }

    private async Task AudioOptions()
    {
        protocol?.Notify("logs", new { action = "soundSettings" });
        var owner = Guid.NewGuid();
        var inputs = AudioService.Endpoints(true);
        var outputs = AudioService.Endpoints(false);
        string[] Names(bool capture, List<AudioService.Endpoint> rows)
        {
            var role = capture ? T("默认通信设备", "Default communications device") : T("默认多媒体设备", "Default media device");
            var id = AudioService.ActiveId(capture, "");
            var device = rows.FirstOrDefault(v => v.Id == id);
            var label = device == null ? role : $"{role} · {device.Name}";
            return [label, .. rows.Select(v => v.Name)];
        }
        var inputLabels = Names(true, inputs);
        var outputLabels = Names(false, outputs);
        var input = Choice(T("麦克风", "Microphone"), inputLabels, inputs.FindIndex(d => d.Id == audio.InputId) + 1);
        var output = Choice(T("扬声器", "Speakers"), outputLabels, outputs.FindIndex(d => d.Id == audio.OutputId) + 1);
        var preset = Choice(T("处理方式", "Processing mode"),
            [T("Windows 加强降噪（环境嘈杂）", "Windows + noise reduction (noisy places)"),
             T("仅用 Windows 处理（降噪耳机）", "Windows only (noise-cancelling headset)"),
             T("回声消除与自动音量（推荐）", "Echo control & auto volume (recommended)")], audio.Preset);
        Identify(input, "AudioInput");
        Identify(output, "AudioOutput");
        Identify(preset, "AudioPreset");
        var currentInput = Identify(Secondary(""), "CurrentAudioInput");
        var currentOutput = Identify(Secondary(""), "CurrentAudioOutput");
        currentInput.TextAlignment = currentOutput.TextAlignment = TextAlignment.Right;
        bool hasMic = false, hasSpeakers = false;
        var routeNote = Secondary("");
        var openSound = Identify(new HyperlinkButton
        {
            Content = T("打开 Windows 声音设置", "Open Windows sound settings"),
            NavigateUri = new Uri("ms-settings:sound"),
            Padding = new Thickness(0, 2, 0, 2)
        }, "WindowsSoundSettings");
        var processing = Identify(Secondary(""), "ProcessingStatus");
        var processorDetails = Secondary("");
        var processingInfo = Identify(new Button
        {
            Content = Glyph("\uE946", 17), Style = Design("ChirpTool"),
            Flyout = new Flyout { Content = processorDetails }
        }, "AudioProcessingDetails");
        processorDetails.MaxWidth = 300;
        Label(processingInfo, T("查看处理详情", "How this works"));
        int? requestedGain = null;
        var gainLimit = Range(T("轻声最多放大多少", "Maximum boost for quiet voices"), audio.AdaptiveGainDb,
            value => requestedGain = value, out var gainSlider, 1, " dB", 0, AudioService.MaximumAdaptiveGainDb);
        Identify(gainSlider, "AdaptiveGainLimit");
        gainSlider.LargeChange = 5;
        var gainHelp = Secondary(T("设为 0 时仍会降噪和消除回声。", "Noise and echo control stay on at 0."));
        AutomationProperties.SetHelpText(gainSlider, gainHelp.Text);
        var resetGain = Identify(QuietButton(T("恢复默认放大量", "Reset boost"), () =>
        {
            gainSlider.Value = AudioService.MaximumAdaptiveGainDb;
            return Task.CompletedTask;
        }, glyph: "\uE777"), "ResetAdaptiveGainLimit");
        resetGain.Style = Design("ChirpSecurityAction");
        var gainSettings = Stack(gainLimit,
            SliderScale(T("不放大", "No boost"), "", T("放大更多", "More boost")),
            Line(gainHelp, trailing: resetGain));
        gainSettings.Spacing = 0;
        // Coalesce pointer movement into one native update per UI tick.
        // A final change is also committed when closing the dialog.
        void ApplyGain()
        {
            if (requestedGain is not int value) return;
            requestedGain = null;
            if (value == audio.AdaptiveGainDb) return;
            try
            {
                audio.SetAdaptiveGain(value);
                DesktopStorage.Set("adaptiveGainDb", audio.AdaptiveGainDb);
            }
            catch (Exception error) when (error is IOException or EntryPointNotFoundException or DllNotFoundException)
            {
                MuteLocally();
                gainSlider.Value = audio.AdaptiveGainDb;
                requestedGain = null;
                Notice(Error("AUDIO_PROCESSING_FAILED"), InfoBarSeverity.Error);
            }
        }
        var updating = false;
        void RestoreChoices()
        {
            input.SelectedIndex = inputs.FindIndex(d => d.Id == audio.InputId) + 1;
            output.SelectedIndex = outputs.FindIndex(d => d.Id == audio.OutputId) + 1;
            var micId = AudioService.ActiveId(true, audio.InputId);
            var speakerId = AudioService.ActiveId(false, audio.OutputId);
            var mic = inputs.FirstOrDefault(d => d.Id == micId);
            var speaker = outputs.FirstOrDefault(d => d.Id == speakerId);
            hasMic = mic != null;
            hasSpeakers = speaker != null;
            currentInput.Text = mic?.Name ?? T("未连接", "Not connected");
            currentOutput.Text = speaker?.Name ?? T("未连接", "Not connected");
            currentInput.Visibility = Visible(mic == null);
            currentOutput.Visibility = Visible(speaker == null);
            ToolTipService.SetToolTip(input, input.SelectedItem as string);
            ToolTipService.SetToolTip(output, output.SelectedItem as string);
            currentInput.Style = Design(hasMic ? "ChirpSecondary" : "ChirpAmberText");
            currentOutput.Style = Design(hasSpeakers ? "ChirpSecondary" : "ChirpAmberText");
            AutomationProperties.SetHelpText(input, currentInput.Text);
            AutomationProperties.SetHelpText(output, currentOutput.Text);
            preset.SelectedIndex = audio.Preset;
            gainSettings.Visibility = Visible(!audio.Communications);
            openSound.Visibility = Visible(!hasMic || !hasSpeakers);
            routeNote.Style = Design(!hasMic || !hasSpeakers || routeFellBack ? "ChirpAmberText" : "ChirpSecondary");
            routeNote.Text = !hasMic && !hasSpeakers ? T("未检测到声音设备。请接入耳机或麦克风。",
                "No audio devices found. Connect a headset or microphone.") :
                !hasMic ? T("请连接麦克风，并检查 Windows 麦克风权限。", "Connect a microphone and check microphone access in Windows.") :
                !hasSpeakers ? T("请连接耳机或扬声器。", "Connect headphones or speakers.") :
                routeFellBack ? T("所选设备已断开，已恢复系统默认设备。", "Device disconnected. Using Windows defaults.") :
                call == null ? T("重启 Chirp 后跟随系统默认设备，音量设置会保留。", "Chirp keeps your volume settings and uses Windows defaults on restart.") :
                T("切换设备会将麦克风静音。重启 Chirp 后跟随系统默认设备。", "Switching devices mutes your mic. Chirp uses Windows defaults on restart.");
        }
        void Reload()
        {
            if (updating) return;
            updating = true;
            try
            {
                // Windows can change its default without any devices being added or removed.
                inputs = AudioService.Endpoints(true);
                outputs = AudioService.Endpoints(false);
                var newInputs = Names(true, inputs);
                var newOutputs = Names(false, outputs);
                if (!inputLabels.SequenceEqual(newInputs)) input.ItemsSource = inputLabels = newInputs;
                if (!outputLabels.SequenceEqual(newOutputs)) output.ItemsSource = outputLabels = newOutputs;
                RestoreChoices();
            }
            finally { updating = false; }
        }
        void Change(object sender, SelectionChangedEventArgs args)
        {
            if (updating || input.SelectedIndex < 0 || output.SelectedIndex < 0 || preset.SelectedIndex < 0) return;
            updating = true;
            try
            {
                ApplyGain();
                ChangeRoute(new AudioRoute(input.SelectedIndex == 0 ? "" : inputs[input.SelectedIndex - 1].Id,
                    output.SelectedIndex == 0 ? "" : outputs[output.SelectedIndex - 1].Id, preset.SelectedIndex));
                routeFellBack = false;
            }
            catch (Exception) { RevokeEntryMic(); MuteLocally(); Notice(Error("AUDIO_DEVICE_UNAVAILABLE"), InfoBarSeverity.Error); }
            finally { RestoreChoices(); updating = false; }
        }
        RestoreChoices();
        input.SelectionChanged += Change;
        output.SelectionChanged += Change;
        preset.SelectionChanged += Change;
        var activate = Identify(Switch(T("语音激活", "Voice activation"), audio.Activation), "VoiceActivation");
        var originalThreshold = audio.Threshold;
        var threshold = Stack(
            Range(T("触发音量", "Activation level"), audio.Threshold,
                v => { audio.Threshold = v; DesktopStorage.Set("threshold", v); }, out var thresholdSlider, 1, " dBFS", -80, -10,
                describe: v => v == -45 ? T("默认", "Default") :
                    v < -45 ? T("更容易触发", "More sensitive") : T("需要更大声", "Louder voice needed")),
            SliderScale(T("轻声也能触发", "More sensitive"), "", T("减少环境声触发", "Less background noise")));
        Identify(thresholdSlider, "ActivationThreshold");
        threshold.Visibility = Visible(activate.IsOn);
        activate.Toggled += (_, _) =>
        {
            audio.Activation = activate.IsOn;
            threshold.Visibility = Visible(activate.IsOn);
            if (activate.IsOn) threshold.StartBringIntoView();
            DesktopStorage.Set("activation", activate.IsOn ? 1 : 0);
            protocol?.Notify("logs", new { action = "voiceActivation", enabled = activate.IsOn });
        };
        var meter = Identify(new ProgressBar
        {
            Minimum = -80, Maximum = 0, Value = -80, Height = 6, Style = Design("ChirpInputLevel")
        }, "MicrophoneLevel");
        Label(meter, T("麦克风收音强度", "Microphone level"));
        // Divide the live level visually. Keep a single accessible range and
        // the continuous scale used to position the voice activation marker.
        var divisions = new Grid { IsHitTestVisible = false };
        var dividerStyle = Design("ChirpMeterDivider");
        for (var i = 0; i < 20; i++)
        {
            divisions.ColumnDefinitions.Add(new ColumnDefinition());
            if (i == 0) continue;
            var cut = new Border { Style = dividerStyle };
            Grid.SetColumn(cut, i);
            divisions.Children.Add(cut);
        }
        var marker = new Border { Style = Design("ChirpMeterThreshold"), IsHitTestVisible = false };
        var before = new ColumnDefinition();
        var after = new ColumnDefinition();
        var levelBar = new Grid
        {
            ColumnDefinitions = { before, new ColumnDefinition { Width = GridLength.Auto }, after },
            Children = { meter, divisions, marker }
        };
        Grid.SetColumnSpan(meter, 3);
        Grid.SetColumnSpan(divisions, 3);
        Grid.SetColumn(marker, 1);
        void MarkThreshold()
        {
            marker.Visibility = Visible(audio.Activation);
            before.Width = new GridLength(audio.Threshold + 80, GridUnitType.Star);
            after.Width = new GridLength(-audio.Threshold, GridUnitType.Star);
        }
        MarkThreshold();
        thresholdSlider.ValueChanged += (_, _) => MarkThreshold();
        activate.Toggled += (_, _) => MarkThreshold();
        var level = Identify(Secondary(""), "MicrophoneStatus");
        var start = ActionButton(T("测试麦克风", "Test microphone"), () =>
        {
            if (call == null && joining == null && !routeSuspended && Owner.AtFront())
            {
                try { audio.StartTest(owner); }
                catch (Exception e) { throw new IOException("AUDIO_INPUT_FAILED", e); }
            }
            return Task.CompletedTask;
        }, true, "\uE720");
        var play = ActionButton(T("停止并试听", "Stop and play"), () => { audio.PlayTest(owner); return Task.CompletedTask; }, true, "\uE768");
        var stop = ActionButton(T("结束测试", "End test"), () => { audio.EndTest(owner); return Task.CompletedTask; }, glyph: "\uE71A");
        Identify(start, "TestMicrophone");
        Identify(play, "PlaySample");
        Identify(stop, "StopSample");
        var explanation = Secondary("");
        var test = WithActions(explanation, Row(start, play, stop), english ? 390 : 340);
        var listen = Identify(Switch(T("收听房间", "Listen to room"), audio.Listen), "RoomListening");
        var listenNote = Secondary("");
        var resume = Identify(ActionButton(T("恢复声音", "Resume audio"), ResumeAudio, true, glyph: "\uE768"), "ResumeRoomAudio");
        listen.Toggled += async (_, _) =>
        {
            if (call != null && !changingListening && listen.IsOn != audio.Listen) await Run(ToggleListening);
        };
        var cuesSwitch = Identify(Switch(T("成员进出提示", "Join and leave sounds"), DesktopStorage.GetInt("sounds", 1) != 0), "PresenceSounds");
        cuesSwitch.Toggled += (_, _) => SetPresenceSounds(cuesSwitch.IsOn);
        var tabs = Tabs("AudioSections", T("声音选项", "Audio options"));
        var devicesTab = Identify(new SelectorBarItem(), "DevicesTab");
        void UpdateTab()
        {
            var label = call == null ? T("设备与试音", "Devices & test") : T("设备与音量", "Devices & volume");
            if (devicesTab.Text != label) devicesTab.Text = label;
        }
        UpdateTab();
        var playbackTab = Identify(new SelectorBarItem { Text = T("播放与提示音", "Playback & alerts") }, "PlaybackTab");
        var processTab = Identify(new SelectorBarItem { Text = T("声音处理", "Processing") }, "ProcessTab");
        tabs.Items.Add(devicesTab);
        tabs.Items.Add(playbackTab);
        tabs.Items.Add(processTab);
        tabs.SelectedItem = devicesTab;

        Grid Picker(ComboBox choice, Gull pose, FrameworkElement? status = null)
        {
            var label = (string)choice.Header;
            choice.Header = null;
            Label(choice, label);
            var heading = Heading(label, 16);
            var field = Stack(status is Button ? Line(heading, trailing: status) : status == null ? heading : Line(status, heading), choice);
            field.Spacing = status is Button ? 0 : 5;
            return Line(field, Illustration(pose, 58));
        }
        Grid Preference(ToggleSwitch toggle, string hint = "")
        {
            var name = (string)toggle.Header;
            toggle.Header = null;
            toggle.MinWidth = 0;
            AutomationProperties.SetHelpText(toggle, hint);
            return Line(Caption(name, hint, 14), trailing: toggle);
        }
        var micVolume = Volume("MicrophoneVolume", T("麦克风音量", "Microphone volume"), audio.InputGain,
            v => { audio.InputGain = v; DesktopStorage.Set("gain", v); }, v => v switch
            {
                0 => T("别人听不到你，试听也没有声音。要停止采集，请静音。", "You and others won’t hear your voice. Mute to stop capture."),
                > 100 => T("听到破音或底噪时，请向左调低音量。", "Your voice is boosted. Lower the volume if you hear distortion or noise."),
                _ => T("向右拖动可以放大你的声音。", "Move right to boost your voice.")
            });
        var routeHelp = Stack(routeNote, openSound);
        routeHelp.Spacing = 0;
        var devices = Stack(Picker(input, Gull.Microphone, currentInput),
            Picker(output, Gull.Speaker, currentOutput), routeHelp, Rule(), micVolume);
        var inputState = Glyph("\uE9D9", 15);
        var meterPanel = Stack(Line(level, inputState), levelBar);
        meterPanel.Spacing = 4;
        var monitor = Inset(test, meterPanel);
        test.GotFocus += (_, _) => monitor.StartBringIntoView();
        monitor.SizeChanged += (_, _) =>
        {
            if (audio.IsTesting(owner)) monitor.StartBringIntoView();
        };
        var outputVolume = Volume("PlaybackVolume", T("Chirp 播放音量", "Chirp playback volume"), audio.Master,
            v => { audio.Master = v; if (v == 0) StopCues(); DesktopStorage.Set("volume", v); }, v => v switch
            {
                0 => T("你将听不到通话、麦克风试听和提示音。", "Calls, microphone tests and alerts are silent."),
                > 100 => T("超过 100% 时只放大通话和试听，提示音保持原音量。", "Above 100%, only calls and microphone tests get louder. Alerts stay at 100%."),
                _ => T("仅调整 Chirp，不影响系统音量。", "Adjusts Chirp only. Windows volume stays the same.")
            });
        var listenRow = Preference(listen);
        var pausedRow = Heading(T("收听房间 · 已暂停", "Room audio paused"), 14);
        var alerts = Stack(Heading(T("房间提示音", "Room alerts"), 16),
            Preference(cuesSwitch, T("关闭后，你离开房间、收到核验邀请或房间安全等级变化时仍有提示音。",
                "You’ll still hear alerts for your own departure, verification invitations and security changes.")));
        alerts.Spacing = 6;
        alerts.VerticalAlignment = VerticalAlignment.Center;
        outputVolume.VerticalAlignment = VerticalAlignment.Center;
        var volumeRow = Line(outputVolume, Illustration(Gull.Music, 68));
        var alertsRow = Line(alerts, Illustration(Gull.Chime, 68));
        var listening = Stack(listenRow, pausedRow, listenNote, resume);
        listening.Spacing = 4;
        var speakerRow = Line(listening, Illustration(Gull.Speaker, 68));
        var outputName = Secondary("");
        outputName.MaxLines = 2;
        outputName.TextTrimming = TextTrimming.CharacterEllipsis;
        var changeOutput = Identify(QuietButton(T("切换设备", "Change device"), () =>
        {
            tabs.SelectedItem = devicesTab;
            output.Focus(FocusState.Programmatic);
            return Task.CompletedTask;
        }, "\uE8AB"), "ChangeOutput");
        changeOutput.Style = Design("ChirpSecurityAction");
        var activeOutput = Stack(Heading(T("当前播放设备", "Playing through"), 15), outputName);
        activeOutput.Spacing = 4;
        activeOutput.VerticalAlignment = VerticalAlignment.Center;
        var deviceRow = Line(activeOutput, Illustration(Gull.Speaker, 68), changeOutput);
        var playback = Stack(volumeRow, speakerRow, deviceRow, Rule(), alertsRow);
        playback.Spacing = 26;
        playback.Margin = new Thickness(0, 5, 0, 6);
        var activationRow = Preference(activate, T("声音够大才会传出。等待时仍会收音，静音可停止采集。",
            "Only send voices above the set level. The mic stays active while waiting. Mute to stop capture."));
        var effects = Stack(Picker(preset, Gull.Mixer, processingInfo), processing, gainSettings, Rule(), activationRow, threshold);
        void SpaceEffects() => effects.Spacing = activate.IsOn ? 7 : 16;
        SpaceEffects();
        activate.Toggled += (_, _) => SpaceEffects();
        threshold.Spacing = 4;
        var sectionPanel = Stack(devices, monitor, playback, effects);
        devices.Spacing = 13;
        sectionPanel.Spacing = 10;
        void UpdateMonitor()
        {
            // Never hide the stop button while a local recording is running.
            var ownsTest = audio.OwnsTest(owner);
            var recording = audio.IsTesting(owner);
            var showTest = call == null && (tabs.SelectedItem == devicesTab || ownsTest || tabs.SelectedItem == processTab && activate.IsOn);
            var showMeter = (audio.HasInput || call != null) && (tabs.SelectedItem != playbackTab || recording);
            test.Visibility = Visible(showTest);
            processing.Visibility = Visible(!ownsTest);
            meterPanel.Visibility = Visible(showMeter);
            monitor.Visibility = Visible(showTest || showMeter);
            var followStart = recording && start.FocusState == FocusState.Keyboard;
            start.Visibility = Visible(!ownsTest);
            play.Visibility = Visible(recording);
            stop.Visibility = Visible(ownsTest);
            play.IsEnabled = hasSpeakers && audio.HasClip(owner);
            if (followStart) (play.IsEnabled ? play : stop).Focus(FocusState.Keyboard);
            if (showMeter)
            {
                var db = audio.Level;
                var live = audio.HasInput;
                var waiting = audio.Activation && !audio.GateOpen;
                var state = !live ? (CanMute ? T("麦克风正在准备，暂未收音", "Preparing the mic. No input yet.") :
                    T("麦克风已静音，在通话栏开麦后才会收音。", "Mic muted. Unmute in the call controls to start capturing.")) :
                    audio.InputGain == 0 ? T("正在收音，麦克风音量为零", "Mic active. Volume is zero.") :
                    db <= -80 ? T("正在收音，暂未检测到声音", "Listening. No sound detected yet.") :
                    waiting ? T("正在收音，等待声音达到触发音量", "Mic active. Waiting for a louder voice.") :
                    recording ? T("已检测到声音", "Sound detected") : T("麦克风正在收音", "Microphone active");
                inputState.Glyph = !live && !CanMute ? "\uEC54" : "\uE9D9";
                level.Text = state;
                meter.Value = live ? Math.Clamp(db, -80, 0) : -80;
                levelBar.Visibility = Visible(live);
            }
            if (!showTest) return;
            var startStyle = Design(audio.InputGain == 0 || audio.Master == 0 ? "ChirpButton" : "ChirpPrimary");
            if (start.Style != startStyle) start.Style = startStyle;
            var seconds = (audio.TestRemaining(owner) + 999) / 1000;
            explanation.Text = recording ? T($"录音中 · 剩余 {seconds} 秒\n请说话，可回听最后 3 秒", $"Recording · {seconds}s left\nHear the last 3 seconds") :
                ownsTest ? T("正在试听", "Playing sample") :
                !hasMic ? T("接入麦克风即可测试，回听还需要耳机或扬声器。", "Connect a mic to test. Use headphones or speakers to listen back.") :
                !hasSpeakers ? T("没有播放设备，只能查看收音音量。", "Without speakers you can only check the input level.") :
                audio.InputGain == 0 ? T("请先调高麦克风音量，才能听到自己的声音。", "Turn up your microphone to hear your voice.") :
                audio.Master == 0 ? T("试听前，请在「播放与提示音」调高播放音量。", "Turn up Chirp volume in Playback to hear your test.") :
                tabs.SelectedItem == processTab ? T("可以试音检查触发音量。", "Test the activation level.") :
                T("点「测试麦克风」再说话，10 秒内停止并试听。仅回听最后 3 秒，不保存、不上传。",
                    "Select Test microphone, then speak. Stop within 10 seconds to hear the last 3. Nothing is saved or sent.");
        }
        void SelectSection()
        {
            devices.Visibility = Visible(tabs.SelectedItem == devicesTab);
            effects.Visibility = Visible(tabs.SelectedItem == processTab);
            playback.Visibility = Visible(tabs.SelectedItem == playbackTab);
            UpdateMonitor();
        }
        tabs.SelectionChanged += (_, _) =>
        {
            SelectSection();
            if (sectionPanel.IsLoaded) Reveal(sectionPanel, 5, 170);
        };
        SelectSection();
        var options = Dialogs.Box(XamlRoot, T("声音与麦克风", "Sound and microphone"), sectionPanel,
            T("完成", "Done"), minWidth: 490, tabs: tabs, preferredHeight: english ? 530 : 508, compactPadding: true);
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        void Update()
        {
            ApplyGain();
            resetGain.IsEnabled = gainSlider.Value != AudioService.MaximumAdaptiveGainDb;
            audio.UpdateTest(owner);
            var close = audio.OwnsTest(owner) ? T("结束测试并关闭", "End test and close") : T("完成", "Done");
            if (options.CloseButtonText != close)
            {
                options.CloseButtonText = close;
                options.CloseButtonStyle = Design(audio.OwnsTest(owner) ? "ChirpSurfaceButton" : "ChirpDialogButton");
            }
            bool changes = !routeSuspended && !changingMicrophone && !audio.TestBusy && joining == null;
            input.IsEnabled = changes && inputs.Count > 0;
            output.IsEnabled = changes && outputs.Count > 0;
            preset.IsEnabled = changes;
            bool interrupted = routeSuspended || call.Bool("interrupted");
            speakerRow.Visibility = Visible(call.Bool("formal"));
            deviceRow.Visibility = Visible(!call.Bool("formal"));
            outputName.Text = currentOutput.Text;
            changeOutput.IsEnabled = output.IsEnabled;
            UpdateTab();
            listenRow.Visibility = Visible(!interrupted);
            pausedRow.Visibility = Visible(interrupted);
            listen.IsEnabled = !changingListening && !interrupted;
            listenNote.Style = Design(interrupted ? "ChirpAmberText" : "ChirpSecondary");
            listenNote.Text = interrupted ? T("恢复声音后，麦克风会保持静音。", "Your mic will stay muted when audio resumes.") :
                MicLive && !audio.Listen ? T("已暂停收听，麦克风仍然开启。", "Listening is off. Your microphone is still on.") :
                T("暂停收听不会将麦克风静音。", "Pausing playback won’t mute your microphone.");
            resume.Visibility = Visible(interrupted && call.Bool("formal"));
            resume.IsEnabled = !resumingAudio;
            if (call != null && !changingListening && listen.IsOn != audio.Listen) listen.IsOn = audio.Listen;
            UpdateMonitor();
            start.IsEnabled = changes && hasMic && !audio.HasInput && call == null;
            processing.Text = audio.Preset switch
            {
                0 => T("适合周围有风声或键盘声的环境。", "For background noise like wind or typing."),
                AudioService.SoftwarePreset => T("适合外放或说话忽轻忽重时使用。", "For speakerphone calls or voices that vary in volume."),
                _ => T("适合已经带有降噪功能的耳机。", "For headsets with built-in noise reduction.")
            };
            if (call != null)
                processing.Text += MicLive ? T("更改会立即生效。", " Changes apply now.") :
                    T("更改将在下次开麦时生效。", " Changes apply when you unmute.");
            var mode = audio.Preset switch
            {
                0 => T("由 Windows 先处理声音，再进一步降低周围噪声。", "Chirp reduces background noise after Windows processes your voice."),
                AudioService.SoftwarePreset when audio.AdaptiveGainDb == 0 =>
                    T("减轻回声和周围噪声，不会自动放大轻声。", "Reduces echo and background noise without boosting quiet voices."),
                AudioService.SoftwarePreset => T("减轻扬声器回声和周围噪声。\n轻声说话时，自动调高你的音量。", "Reduces speaker echo and background noise. Boosts your voice when you speak softly."),
                _ => T("由 Windows 处理通话声音，效果取决于你的设备。", "Windows processes your voice. Results depend on your device.")
            };
            processorDetails.Text = !audio.HasInput ? mode : (audio.ProcessingConfirmed ?
                T("已开始处理麦克风的声音。\n", "Processing sound from your microphone.\n") :
                T("正在等待麦克风收音。\n", "Waiting for sound from your microphone.\n")) + mode;
        }
        timer.Tick += (_, _) => Update();
        try
        {
            RoutesChanged += Reload;
            Update();
            timer.Start();
            await Dialogs.Show(options);
            if (audio.Threshold != originalThreshold)
                protocol?.Notify("logs", new { action = "voiceThreshold" });
        }
        finally { RoutesChanged -= Reload; timer.Stop(); ApplyGain(); audio.EndTest(owner); }
    }
    private (StackPanel View, Action<JsonNode> Refresh) MemberAudio(string id, Func<JsonNode?> peer)
    {
        var volume = Range(T("我听到的对方音量", "Their volume on this PC"), (int)audio.PeerVolume(id), value =>
        {
            if (peer() != null) audio.SetPeerVolume(id, value);
        }, out var level, 5, valueId: "PeerVolumeValue");
        Identify(level, "PeerVolume");
        var quiet = Identify(new Button { Style = Design("ChirpButton") }, "PeerMute");
        var reset = Identify(QuietButton(T("恢复 100%", "Reset to 100%"), () =>
        {
            if (peer() != null) level.Value = 100;
            return Task.CompletedTask;
        }, glyph: "\uE777"), "ResetPeerVolume");
        reset.Style = Design("ChirpSecurityAction");
        var controls = Row(quiet, reset);
        void UpdateMute()
        {
            var previous = audio.RestoreVolume(id);
            reset.Visibility = Visible(level.Value != 0 || previous != 100);
            reset.IsEnabled = level.Value != 100;
            quiet.Content = level.Value == 0 ?
                T($"取消静音（{previous}%）", $"Unmute ({previous}%)") : T("仅将此人静音", "Mute this member");
        }
        UpdateMute();
        level.ValueChanged += (_, _) => UpdateMute();
        quiet.Click += (_, _) =>
        {
            if (peer() != null) level.Value = level.Value == 0 ? audio.RestoreVolume(id) : 0;
        };
        var track = Text("", 13, "ChirpHeading");
        var network = Identify(Text("", 13), "PeerNetwork");
        var verified = Secondary("", 12);
        var retry = Identify(ActionButton(T("重试接收语音", "Retry receiving audio"), async () =>
        {
            if (peer() != null) await RetryReception(id);
        }, glyph: "\uE72C"), "RetryPeerAudio");
        var details = Identify(Stack(track, network, verified), "PeerReception");
        details.Spacing = 8;
        ToolTipService.SetToolTip(details, T("收听开关仅表示意愿。最近通过验证的语音帧不能证明对方听到了声音。",
            "Listening shows intent. A verified frame does not prove the other member heard audio."));
        var scale = SliderScale("0%", "100%", "200%");
        var mixer = Stack(volume, scale, controls);
        mixer.Spacing = 4;
        var audioControls = new Border { Style = Design("ChirpInset"), Child = mixer };
        var diagnostics = DetailSection(T("语音连接详情", "Audio connection"), "\uE701", details, "PeerConnection");
        var awaiting = Secondary(T("正在等待对方的语音状态。", "Waiting for their audio status."));
        var delayed = Line(Secondary(T("这位成员的语音有延迟", "Audio from this member is delayed")), trailing: retry);
        delayed.ColumnSpacing = 8;
        var view = Stack(awaiting, audioControls, delayed, diagnostics);
        void Refresh(JsonNode current)
        {
            var now = AudioService.Now;
            var d = Reception(current);
            var received = RoomSecurity.Controls(CurrentCall, current, now);
            awaiting.Visibility = Visible(received is (null, null));
            delayed.Visibility = Visible(CallReception.Delayed(d, level.Value) && MediaOpen);
            retry.IsEnabled = !retryingAudio;
            network.Visibility = verified.Visibility = Visible(d != null);
            if (d is null)
            {
                track.Text = !audio.Listen ? T("本机已暂停收听", "Listening paused on this PC") :
                    T("收到对方语音后，这里会显示连接质量。", "No audio received yet. Connection quality will appear once audio arrives.");
                network.Text = verified.Text = "";
                return;
            }
            var state = !d.Bool("published") ? T("对方还未发送语音", "No audio from this member yet") :
                CallReception.Delayed(d, level.Value) ? T("语音接收延迟", "Audio delayed") :
                !d.Bool("subscribed") ? T("等待接收语音", "Waiting for audio") :
                d.Bool("muted") ? T("语音已静音", "Audio muted") : T("语音已连接", "Audio connected");
            var at = d.Num("verifiedAt");
            var seconds = Math.Max(0, now - at) / 1000;
            verified.Text = at <= 0 || at > now ? T("本轮还未收到已验证的语音", "No verified audio in this round yet") :
                seconds == 0 ? T("刚刚收到已验证的语音", "Verified audio received just now") :
                T($"上次收到已验证的语音 · {seconds} 秒前", $"Last verified audio · {seconds} s ago");
            bool fresh = CallReception.Fresh(d.Num("measuredAt"), now);
            string jitter = DesktopText.Milliseconds(fresh ? d["jitter"] : null, DisplayCulture);
            string rtt = DesktopText.Milliseconds(fresh ? d["rtt"] : null, DisplayCulture);
            string lost = fresh ? d["lost"]?.ToString() ?? "—" : "—";
            string quality = d.Str("quality") switch
            {
                "EXCELLENT" => T("很好", "Excellent"), "GOOD" => T("良好", "Good"),
                "POOR" => T("较差", "Poor"), "LOST" => T("连接丢失", "Lost"), _ => "—"
            };
            track.Text = state + T($" · 连接质量 {quality}", $" · Quality {quality}");
            network.Text = T($"往返延迟 {rtt}    抖动 {jitter}\n收包 {d.Num("packets")}    丢包 {lost}    拒收包 {d.Num("rejected")}",
                $"Round trip {rtt}    Jitter {jitter}\nPackets {d.Num("packets")}    Lost {lost}    Rejected {d.Num("rejected")}");
        }
        return (view, Refresh);
    }
}
