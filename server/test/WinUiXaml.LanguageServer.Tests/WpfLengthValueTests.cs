using System.Collections.Immutable;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using WinUiXaml.LanguageServer;
using WinUiXaml.Workspace;

namespace WinUiXaml.LanguageServer.Tests;

/// <summary>WPF reads a number with the converter of its property, which may take units and Auto. WinUI has no units.</summary>
public sealed class WpfLengthValueTests
{
    // The names and attributes of the WPF members. A reference assembly may name the converter as a type or as text.
    private const string Members = """
        namespace System.Windows { public class LengthConverter { } public class FontSizeConverter { } public class UIElement { } }
        namespace App { public class TemperatureConverter { } }
        namespace ROOT { public class Page : System.Windows.UIElement { } }
        namespace ROOT.Controls
        {
            using System.ComponentModel;
            public class TextBlock : System.Windows.UIElement
            {
                [TypeConverter(typeof(System.Windows.FontSizeConverter))] public double FontSize { get; set; }
                [TypeConverter("System.Windows.LengthConverter, PresentationFramework, Version=11.0.0.0")] public virtual double Width { get; set; }
                [TypeConverter(typeof(App.TemperatureConverter))] public double Temperature { get; set; }
                public double Opacity { get; set; }
            }
            public class Label : TextBlock { public override double Width { get; set; } }
            public class Canvas
            {
                [TypeConverter(typeof(System.Windows.LengthConverter))] public static double GetLeft(System.Windows.UIElement element) => 0;
                public static void SetLeft(System.Windows.UIElement element, double length) { }
            }
        }
        """;

    private static int Errors(string element, XamlFrameworkProfile profile)
    {
        var source = Members.Replace("ROOT", profile == XamlFrameworkProfile.WinUi ? "Microsoft.UI.Xaml" : "System.Windows");
        var typeSystem = XamlTypeSystem.FromCompilation(
            CSharpCompilation.Create("App", new[] { CSharpSyntaxTree.ParseText(source) },
                ((string)AppContext.GetData("TRUSTED_PLATFORM_ASSEMBLIES")!).Split(Path.PathSeparator)
                    .Where(path => Path.GetFileName(path).StartsWith("System.", StringComparison.Ordinal))
                    .Select(path => MetadataReference.CreateFromFile(path)),
                new CSharpCompilationOptions(OutputKind.DynamicallyLinkedLibrary)),
            ImmutableArray<IAssemblySymbol>.Empty, profile);
        var xaml = "<Page xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><" + element + " /></Page>";
        return XamlValidator.Validate(new TextDocument("file:///a.xaml", xaml, null, false), typeSystem)
            .Count(diagnostic => diagnostic.Code == XamlValidator.InvalidAttributeValueCode);
    }

    [Theory]
    [InlineData("TextBlock FontSize=\"12pt\"")]
    [InlineData("TextBlock FontSize=\"12\"")]
    [InlineData("TextBlock FontSize=\"0.5 IN\"")]
    [InlineData("TextBlock Width=\"10cm\"")]
    [InlineData("TextBlock Width=\"96px\"")]
    [InlineData("TextBlock Width=\"Auto\"")]
    [InlineData("Label Width=\"10cm\"")]
    [InlineData("TextBlock Canvas.Left=\"1in\"")]
    [InlineData("TextBlock Canvas.Left=\"Auto\"")]
    [InlineData("TextBlock Opacity=\"0.5\"")]
    [InlineData("TextBlock Temperature=\"20C\"")]
    public void ValuesOfTheConverter_AreAccepted(string element) => Assert.Equal(0, Errors(element, XamlFrameworkProfile.Wpf));

    [Theory]
    [InlineData("TextBlock FontSize=\"abc\"")]
    [InlineData("TextBlock FontSize=\"pt\"")]
    [InlineData("TextBlock FontSize=\"12em\"")]
    [InlineData("TextBlock FontSize=\"Auto\"")]
    [InlineData("TextBlock Width=\"abc\"")]
    [InlineData("TextBlock Canvas.Left=\"abc\"")]
    [InlineData("TextBlock Opacity=\"50pt\"")]
    public void OtherValues_StayErrors(string element) => Assert.Equal(1, Errors(element, XamlFrameworkProfile.LibreWpf));

    [Theory]
    [InlineData("TextBlock FontSize=\"12pt\"", 1)]
    [InlineData("TextBlock Width=\"Auto\"", 0)]
    [InlineData("TextBlock Opacity=\"Auto\"", 0)]
    public void WinUI_IsUnchanged(string element, int errors) => Assert.Equal(errors, Errors(element, XamlFrameworkProfile.WinUi));
}
