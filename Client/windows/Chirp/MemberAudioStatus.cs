using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private static bool IsSpeaking(JsonNode? peer) => peer.Bool("mic") && peer.Bool("speaking");

    private sealed class MemberAudioIndicator
    {
        private readonly FontIcon icon = Glyph("", 15);
        private readonly TextBlock caption = Secondary("", 12.5);
        public StackPanel View { get; }

        public MemberAudioIndicator()
        {
            View = Stack(icon, caption);
            View.Orientation = Orientation.Horizontal;
            View.Spacing = 5;
        }

        public void Update(bool? enabled, bool emphasized, string glyph, string title, bool showLabel)
        {
            icon.Glyph = glyph;
            icon.Style = emphasized ? Design("ChirpBrandIcon") : null;
            if (!emphasized) icon.Foreground = ThemeBrush(enabled == true ? "InkBrush" : "QuietBrush");
            icon.Opacity = enabled == false ? 0.72 : 1.0;
            caption.Text = showLabel ? title : enabled is null ? "?" : "";
            caption.Visibility = Visible(caption.Text.Length > 0);
            if (AutomationProperties.GetName(View) != title) Label(View, title);
        }
    }

    private (FrameworkElement View, Func<JsonNode?, string> Update) MemberAudioIndicators(bool showLabels)
    {
        var mic = new MemberAudioIndicator();
        var speaker = new MemberAudioIndicator();
        var view = Stack(mic.View, speaker.View);
        view.Orientation = showLabels ? Orientation.Vertical : Orientation.Horizontal;
        view.HorizontalAlignment = showLabels ? HorizontalAlignment.Left : HorizontalAlignment.Center;
        view.Spacing = showLabels ? 6 : 12;
        Border? pill = showLabels ? null : new Border
        {
            CornerRadius = new CornerRadius(11),
            Padding = new Thickness(10, 4, 10, 4),
            BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = view
        };

        string Update(JsonNode? peer)
        {
            var microphone = peer?["mic"]?.GetValue<bool>();
            var listening = peer?["listening"]?.GetValue<bool>();
            var speaking = IsSpeaking(peer);
            var micTitle = microphone switch
            {
                true when speaking => L("正在讲话"),
                true => L("麦克风已开启"),
                false => L("麦克风已静音"),
                null => L("麦克风状态待同步")
            };
            var playbackTitle = listening switch
            {
                true => L("房间收听已开启"),
                false => L("房间收听已暂停"),
                null => L("收听状态待同步")
            };
            mic.Update(microphone, speaking || (showLabels && microphone == true), microphone == false ? "\uEC54" : "\uE720", micTitle, showLabels);
            speaker.Update(listening, showLabels && listening == true, listening == false ? "\uE74F" : "\uE767", playbackTitle, showLabels);
            if (pill is not null)
            {
                pill.Background = ThemeBrush(speaking ? "SpeakingSurfaceBrush" : "SubtleBrush");
                pill.BorderBrush = ThemeBrush(speaking ? "SpeakingInkBrush" : "EdgeBrush");
            }
            return micTitle + " · " + playbackTitle;
        }
        return ((FrameworkElement?)pill ?? view, Update);
    }
}
