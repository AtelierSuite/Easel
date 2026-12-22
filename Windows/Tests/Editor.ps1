param([Parameter(Mandatory)][string]$Executable)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$fixture = Join-Path ([IO.Path]::GetTempPath()) ("EaselTest-" + [guid]::NewGuid() + ".png")
[IO.File]::WriteAllBytes($fixture, [Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))

function Find-EditorElement([string]$Id) {
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    for ($i = 0; $i -lt 80; $i++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Easel exited while waiting for $Id" }
        if ($app.MainWindowHandle -ne [IntPtr]::Zero) {
            $window = [Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
            $element = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
            if ($element) { return $element }
        }
        Start-Sleep -Milliseconds 150
    }
    throw "Missing control $Id"
}

try {
    $app = Start-Process -FilePath $Executable -ArgumentList ('"' + $fixture + '"') -PassThru
    $toggle = [Windows.Automation.TogglePattern]::Pattern
    foreach ($tool in 'select','crop','transform','shape','brush','gradient','nodes') {
        $element = Find-EditorElement "Tool-$tool"
        $pattern = $element.GetCurrentPattern($toggle)
        $pattern.Toggle()
        Start-Sleep -Milliseconds 250
        if ($pattern.Current.ToggleState -ne 'On') { throw "Failed to select $tool" }
        $null = Find-EditorElement 'ToolSettings'
    }
    (Find-EditorElement 'DocumentButton').GetCurrentPattern($toggle).Toggle()
    foreach ($page in 'history','comps','artboards') {
        $item = Find-EditorElement "Panel-$page"
        $item.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $null = Find-EditorElement "Content-$page"
    }
    function Invoke-EditorCommand([string]$Id) {
        $element = Find-EditorElement $Id
        for ($i = 0; $i -lt 80 -and !$element.Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 100 }
        $element.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 400
    }
    Invoke-EditorCommand 'Add-artboards'
    Invoke-EditorCommand 'UndoButton'
    Invoke-EditorCommand 'RedoButton'
    Invoke-EditorCommand 'UndoButton'
    if ((Find-EditorElement 'UndoButton').Current.IsEnabled) { throw "Unexpected edits after undo" }
    Write-Output "Editor tool, document panel and undo tests passed"
}
finally {
    if ($app -and !$app.HasExited) {
        $null = $app.CloseMainWindow()
        if (!$app.WaitForExit(10000)) { throw "Test window failed to close" }
    }
    Remove-Item -LiteralPath $fixture
}
