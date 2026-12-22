using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Easel;

public sealed partial class MainWindow
{
    static string Capital(string id) => char.ToUpperInvariant(id[0]) + id[1..];
    static ComboBox Choices(string title, string ids, string current, Action<string> set, Func<string, string> label)
    {
        var values = ids.Split(' ');
        var combo = new ComboBox { Header = Loc.T(title), HorizontalAlignment = HorizontalAlignment.Stretch,
            ItemsSource = values.Select(label).ToArray(), SelectedIndex = Array.IndexOf(values, current) };
        combo.SelectionChanged += (_, _) => { if (combo.SelectedIndex >= 0) set(values[combo.SelectedIndex]); };
        return combo;
    }
}
