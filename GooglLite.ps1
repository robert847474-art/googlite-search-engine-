param(
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Script:WorkspaceDir = Split-Path -Parent $Script:AppDir
$Script:UserAgent = "GooglLite/1.0 (+local Windows app)"
$Script:OpenAIModel = "gpt-4.1-mini"

function Get-EnvSetting {
    param([Parameter(Mandatory = $true)][string]$Name)

    $processValue = [Environment]::GetEnvironmentVariable($Name, "Process")
    if (-not [string]::IsNullOrWhiteSpace($processValue)) {
        return $processValue.Trim()
    }

    $candidateFiles = @(
        (Join-Path $Script:AppDir ".env.local"),
        (Join-Path $Script:WorkspaceDir ".env.local"),
        (Join-Path $Script:AppDir ".env"),
        (Join-Path $Script:WorkspaceDir ".env")
    )

    foreach ($file in $candidateFiles) {
        if (-not (Test-Path -LiteralPath $file)) {
            continue
        }

        foreach ($line in [System.IO.File]::ReadLines($file)) {
            if ($line -match "^\s*$([regex]::Escape($Name))\s*=\s*(.+?)\s*$") {
                $value = $Matches[1].Trim()
                if (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'"))) {
                    $value = $value.Substring(1, $value.Length - 2)
                }
                if (-not [string]::IsNullOrWhiteSpace($value)) {
                    return $value
                }
            }
        }
    }

    return $null
}

function ConvertTo-SearchUrl {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("Google", "Bing", "DuckDuckGo")][string]$Engine,
        [Parameter(Mandatory = $true)][string]$Query
    )

    $encoded = [uri]::EscapeDataString($Query)
    switch ($Engine) {
        "Google" { "https://www.google.com/search?q=$encoded" }
        "Bing" { "https://www.bing.com/search?q=$encoded" }
        "DuckDuckGo" { "https://duckduckgo.com/?q=$encoded" }
    }
}

function Open-Url {
    param([Parameter(Mandatory = $true)][string]$Url)

    Start-Process $Url | Out-Null
}

function Get-GoogleSuggestions {
    param([Parameter(Mandatory = $true)][string]$Query)

    if ([string]::IsNullOrWhiteSpace($Query)) {
        return @()
    }

    try {
        $encoded = [uri]::EscapeDataString($Query)
        $url = "https://suggestqueries.google.com/complete/search?client=firefox&q=$encoded"
        $response = Invoke-RestMethod -Uri $url -Method Get -Headers @{ "User-Agent" = $Script:UserAgent } -TimeoutSec 8
        return @($response[1] | Select-Object -First 8)
    }
    catch {
        return @()
    }
}

function Add-RelatedTopics {
    param(
        [Parameter(Mandatory = $true)]$Topics,
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$Results
    )

    foreach ($topic in @($Topics)) {
        if ($Results.Count -ge 10) {
            return
        }

        if ($topic.Topics) {
            Add-RelatedTopics -Topics $topic.Topics -Results $Results
            continue
        }

        $text = [string]$topic.Text
        $url = [string]$topic.FirstURL
        if ([string]::IsNullOrWhiteSpace($text) -or [string]::IsNullOrWhiteSpace($url)) {
            continue
        }

        $title = $text
        $snippet = $text
        if ($text.Contains(" - ")) {
            $parts = $text.Split(@(" - "), 2, [System.StringSplitOptions]::None)
            $title = $parts[0]
            $snippet = $parts[1]
        }

        [void]$Results.Add([pscustomobject]@{
            Title = $title
            Snippet = $snippet
            Url = $url
            Source = "DuckDuckGo"
        })
    }
}

function Get-WebResults {
    param([Parameter(Mandatory = $true)][string]$Query)

    $results = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Query)) {
        return @()
    }

    try {
        $encoded = [uri]::EscapeDataString($Query)
        $url = "https://api.duckduckgo.com/?q=$encoded&format=json&no_redirect=1&no_html=1&skip_disambig=1"
        $response = Invoke-RestMethod -Uri $url -Method Get -Headers @{ "User-Agent" = $Script:UserAgent } -TimeoutSec 12

        if (-not [string]::IsNullOrWhiteSpace($response.AbstractText)) {
            [void]$results.Add([pscustomobject]@{
                Title = if ($response.Heading) { [string]$response.Heading } else { $Query }
                Snippet = [string]$response.AbstractText
                Url = if ($response.AbstractURL) { [string]$response.AbstractURL } else { (ConvertTo-SearchUrl -Engine "DuckDuckGo" -Query $Query) }
                Source = if ($response.AbstractSource) { [string]$response.AbstractSource } else { "DuckDuckGo" }
            })
        }

        foreach ($item in @($response.Results)) {
            if ($results.Count -ge 10) {
                break
            }
            if ($item.Text -and $item.FirstURL) {
                [void]$results.Add([pscustomobject]@{
                    Title = [string]$item.Text
                    Snippet = [string]$item.Text
                    Url = [string]$item.FirstURL
                    Source = "DuckDuckGo"
                })
            }
        }

        Add-RelatedTopics -Topics $response.RelatedTopics -Results $results
    }
    catch {
        [void]$results.Add([pscustomobject]@{
            Title = "Open full web search"
            Snippet = "Instant results were not available. Open a full browser search for live results."
            Url = ConvertTo-SearchUrl -Engine "Google" -Query $Query
            Source = "Google"
        })
    }

    if ($results.Count -eq 0) {
        [void]$results.Add([pscustomobject]@{
            Title = "Search Google for '$Query'"
            Snippet = "Open full search results in your browser."
            Url = ConvertTo-SearchUrl -Engine "Google" -Query $Query
            Source = "Google"
        })
        [void]$results.Add([pscustomobject]@{
            Title = "Search DuckDuckGo for '$Query'"
            Snippet = "Open full search results in your browser."
            Url = ConvertTo-SearchUrl -Engine "DuckDuckGo" -Query $Query
            Source = "DuckDuckGo"
        })
    }

    return @($results | Select-Object -First 10)
}

function ConvertFrom-OpenAIText {
    param($Response)

    if ($Response.output_text) {
        return [string]$Response.output_text
    }

    $chunks = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($Response.output)) {
        foreach ($content in @($item.content)) {
            if ($content.text) {
                $chunks.Add([string]$content.text)
            }
        }
    }

    return ($chunks -join "`r`n").Trim()
}

function Invoke-OpenAIText {
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [int]$MaxTokens = 700
    )

    $apiKey = Get-EnvSetting -Name "OPENAI_API_KEY"
    if ([string]::IsNullOrWhiteSpace($apiKey)) {
        throw "OpenAI API key was not found. Set OPENAI_API_KEY in .env.local."
    }

    $model = Get-EnvSetting -Name "OPENAI_MODEL"
    if ([string]::IsNullOrWhiteSpace($model)) {
        $model = $Script:OpenAIModel
    }

    $body = @{
        model = $model
        input = $Prompt
        max_output_tokens = $MaxTokens
    } | ConvertTo-Json -Depth 8

    $headers = @{
        "Authorization" = "Bearer $apiKey"
        "Content-Type" = "application/json"
        "User-Agent" = $Script:UserAgent
    }

    $response = Invoke-RestMethod -Uri "https://api.openai.com/v1/responses" -Method Post -Headers $headers -Body $body -TimeoutSec 35
    $text = ConvertFrom-OpenAIText -Response $response
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw "OpenAI returned an empty answer."
    }

    return $text.Trim()
}

function Get-AIAnswer {
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $true)]$Results
    )

    $snippets = foreach ($result in @($Results | Select-Object -First 5)) {
        "- $($result.Title): $($result.Snippet) [$($result.Url)]"
    }

    $prompt = @"
You are GooglLite, a concise search assistant inside a Windows search app.
Answer the user's search query in clear language.
Use the web snippets below when they are relevant.
If the query may require live or changing information, say that the user should verify by opening the web results.
After the answer, add a short section named "Suggested searches" with 4 refined search queries.

Search query:
$Query

Web snippets:
$($snippets -join "`n")
"@

    Invoke-OpenAIText -Prompt $prompt -MaxTokens 750
}

function Get-ColorBrush {
    param([Parameter(Mandatory = $true)][string]$Color)
    return New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($Color))
}

function New-TextBlock {
    param(
        [string]$Text,
        [int]$Size = 13,
        [string]$Color = "#202124",
        [string]$Weight = "Normal",
        [switch]$Wrap
    )

    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $Text
    $block.FontSize = $Size
    $block.Foreground = Get-ColorBrush $Color
    $block.FontWeight = $Weight
    if ($Wrap) {
        $block.TextWrapping = "Wrap"
    }
    return $block
}

function New-LinkButton {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Color = "#1a73e8"
    )

    $button = New-Object System.Windows.Controls.Button
    $button.Content = $Text
    $button.Tag = $Url
    $button.Cursor = "Hand"
    $button.Margin = "0,10,10,0"
    $button.Padding = "12,6"
    $button.FontSize = 12
    $button.BorderBrush = Get-ColorBrush "#dfe4ea"
    $button.Background = Get-ColorBrush "#ffffff"
    $button.Foreground = Get-ColorBrush $Color
    $button.Add_Click({
        Open-Url -Url ([string]$this.Tag)
    })
    return $button
}

if ($SelfTest) {
    Add-Type -AssemblyName PresentationFramework
    $null = Get-ColorBrush "#4285F4"
    $null = ConvertTo-SearchUrl -Engine "Google" -Query "openai search"
    $keyStatus = if (Get-EnvSetting -Name "OPENAI_API_KEY") { "present" } else { "missing" }
    [pscustomobject]@{
        SelfTest = "passed"
        ApiKey = $keyStatus
        Model = $Script:OpenAIModel
        AppDir = $Script:AppDir
    } | ConvertTo-Json
    return
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GooglLite" Width="1120" Height="760"
        MinWidth="860" MinHeight="620"
        WindowStartupLocation="CenterScreen"
        Background="#f8fbff"
        FontFamily="Segoe UI">
    <Grid Margin="24">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <DockPanel Grid.Row="0" LastChildFill="False" Margin="0,0,0,18">
            <StackPanel DockPanel.Dock="Left" Orientation="Horizontal" VerticalAlignment="Center">
                <TextBlock Text="G" Foreground="#4285F4" FontSize="38" FontWeight="SemiBold"/>
                <TextBlock Text="o" Foreground="#EA4335" FontSize="38" FontWeight="SemiBold"/>
                <TextBlock Text="o" Foreground="#FBBC05" FontSize="38" FontWeight="SemiBold"/>
                <TextBlock Text="g" Foreground="#4285F4" FontSize="38" FontWeight="SemiBold"/>
                <TextBlock Text="l" Foreground="#34A853" FontSize="38" FontWeight="SemiBold"/>
                <TextBlock Text="Lite" Foreground="#EA4335" FontSize="38" FontWeight="SemiBold"/>
            </StackPanel>
            <TextBlock DockPanel.Dock="Right" Name="KeyStatusText" Text="AI ready" FontSize="13" Foreground="#5f6368" VerticalAlignment="Center"/>
        </DockPanel>

        <Border Grid.Row="1" CornerRadius="24" Background="#ffffff" BorderBrush="#dfe4ea" BorderThickness="1" Padding="10" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBox Name="QueryBox" Grid.Column="0" BorderThickness="0" FontSize="18" Padding="16,10" VerticalContentAlignment="Center" Background="Transparent"/>
                <Button Name="SearchButton" Grid.Column="1" Content="Search" Padding="20,10" Margin="8,0,0,0" Background="#4285F4" Foreground="White" BorderBrush="#4285F4" FontWeight="SemiBold"/>
                <Button Name="AiButton" Grid.Column="2" Content="AI Answer" Padding="18,10" Margin="8,0,0,0" Background="#34A853" Foreground="White" BorderBrush="#34A853" FontWeight="SemiBold"/>
                <Button Name="ClearButton" Grid.Column="3" Content="Clear" Padding="16,10" Margin="8,0,0,0" Background="#ffffff" Foreground="#5f6368" BorderBrush="#dfe4ea"/>
            </Grid>
        </Border>

        <WrapPanel Grid.Row="2" Name="SuggestionsPanel" Margin="0,0,0,14"/>

        <Grid Grid.Row="3">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="1.25*"/>
                <ColumnDefinition Width="0.85*"/>
            </Grid.ColumnDefinitions>

            <Border Grid.Column="0" CornerRadius="8" Background="#ffffff" BorderBrush="#e6e9ef" BorderThickness="1" Padding="16" Margin="0,0,12,0">
                <DockPanel>
                    <DockPanel LastChildFill="False" Margin="0,0,0,12" DockPanel.Dock="Top">
                        <TextBlock Text="Web results" FontSize="18" FontWeight="SemiBold" Foreground="#202124" DockPanel.Dock="Left"/>
                        <StackPanel Orientation="Horizontal" DockPanel.Dock="Right">
                            <Button Name="OpenGoogleButton" Content="Google" Padding="10,5" Margin="0,0,6,0" Background="#ffffff" BorderBrush="#dfe4ea" Foreground="#4285F4"/>
                            <Button Name="OpenBingButton" Content="Bing" Padding="10,5" Margin="0,0,6,0" Background="#ffffff" BorderBrush="#dfe4ea" Foreground="#34A853"/>
                            <Button Name="OpenDuckButton" Content="DuckDuckGo" Padding="10,5" Background="#ffffff" BorderBrush="#dfe4ea" Foreground="#EA4335"/>
                        </StackPanel>
                    </DockPanel>
                    <ScrollViewer VerticalScrollBarVisibility="Auto">
                        <StackPanel Name="ResultsPanel"/>
                    </ScrollViewer>
                </DockPanel>
            </Border>

            <Border Grid.Column="1" CornerRadius="8" Background="#ffffff" BorderBrush="#e6e9ef" BorderThickness="1" Padding="16">
                <DockPanel>
                    <TextBlock Text="AI answer and suggestions" FontSize="18" FontWeight="SemiBold" Foreground="#202124" Margin="0,0,0,12" DockPanel.Dock="Top"/>
                    <ScrollViewer VerticalScrollBarVisibility="Auto">
                        <TextBlock Name="AiAnswerText" Text="Search for something, then press AI Answer. GooglLite will use the available snippets plus the OpenAI API to answer and suggest better searches." FontSize="14" LineHeight="21" TextWrapping="Wrap" Foreground="#3c4043"/>
                    </ScrollViewer>
                </DockPanel>
            </Border>
        </Grid>

        <DockPanel Grid.Row="4" Margin="0,12,0,0">
            <TextBlock Name="StatusText" DockPanel.Dock="Left" Text="Ready" FontSize="12" Foreground="#5f6368"/>
            <TextBlock DockPanel.Dock="Right" Text="GooglLite 1.0" FontSize="12" Foreground="#5f6368"/>
        </DockPanel>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

$QueryBox = $window.FindName("QueryBox")
$SearchButton = $window.FindName("SearchButton")
$AiButton = $window.FindName("AiButton")
$ClearButton = $window.FindName("ClearButton")
$SuggestionsPanel = $window.FindName("SuggestionsPanel")
$ResultsPanel = $window.FindName("ResultsPanel")
$AiAnswerText = $window.FindName("AiAnswerText")
$StatusText = $window.FindName("StatusText")
$KeyStatusText = $window.FindName("KeyStatusText")
$OpenGoogleButton = $window.FindName("OpenGoogleButton")
$OpenBingButton = $window.FindName("OpenBingButton")
$OpenDuckButton = $window.FindName("OpenDuckButton")

$Script:LastResults = @()

function Set-Status {
    param(
        [string]$Text,
        [switch]$Busy
    )
    $StatusText.Text = $Text
    if ($Busy) {
        $window.Cursor = "Wait"
    }
    else {
        $window.Cursor = $null
    }
}

function Set-ControlsEnabled {
    param([bool]$Enabled)
    $SearchButton.IsEnabled = $Enabled
    $AiButton.IsEnabled = $Enabled
    $QueryBox.IsEnabled = $Enabled
}

function Get-Query {
    return ([string]$QueryBox.Text).Trim()
}

function Add-SuggestionButton {
    param([string]$Text)

    $button = New-Object System.Windows.Controls.Button
    $button.Content = $Text
    $button.Tag = $Text
    $button.Margin = "0,0,8,8"
    $button.Padding = "12,6"
    $button.Background = Get-ColorBrush "#ffffff"
    $button.BorderBrush = Get-ColorBrush "#dfe4ea"
    $button.Foreground = Get-ColorBrush "#3c4043"
    $button.Cursor = "Hand"
    $button.Add_Click({
        $QueryBox.Text = [string]$this.Tag
        Start-Search
    })
    [void]$SuggestionsPanel.Children.Add($button)
}

function Render-Suggestions {
    param([string[]]$Suggestions)

    $SuggestionsPanel.Children.Clear()
    foreach ($suggestion in @($Suggestions | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique -First 8)) {
        Add-SuggestionButton -Text $suggestion
    }
}

function Render-Results {
    param($Results)

    $ResultsPanel.Children.Clear()
    foreach ($result in @($Results)) {
        $card = New-Object System.Windows.Controls.Border
        $card.CornerRadius = 8
        $card.BorderBrush = Get-ColorBrush "#edf0f5"
        $card.BorderThickness = 1
        $card.Background = Get-ColorBrush "#ffffff"
        $card.Margin = "0,0,0,12"
        $card.Padding = "14"

        $stack = New-Object System.Windows.Controls.StackPanel
        $stack.Children.Add((New-TextBlock -Text $result.Title -Size 16 -Color "#1a0dab" -Weight "SemiBold" -Wrap)) | Out-Null
        if ($result.Url) {
            $stack.Children.Add((New-TextBlock -Text $result.Url -Size 12 -Color "#188038" -Wrap)) | Out-Null
        }
        $stack.Children.Add((New-TextBlock -Text $result.Snippet -Size 13 -Color "#3c4043" -Wrap)) | Out-Null

        $actions = New-Object System.Windows.Controls.WrapPanel
        $actions.Children.Add((New-LinkButton -Text "Open" -Url $result.Url)) | Out-Null
        $actions.Children.Add((New-LinkButton -Text "Google it" -Url (ConvertTo-SearchUrl -Engine "Google" -Query $result.Title) -Color "#EA4335")) | Out-Null
        $stack.Children.Add($actions) | Out-Null

        $card.Child = $stack
        $ResultsPanel.Children.Add($card) | Out-Null
    }
}

function Start-Search {
    $query = Get-Query
    if ([string]::IsNullOrWhiteSpace($query)) {
        Set-Status "Type a search first."
        return
    }

    try {
        Set-ControlsEnabled $false
        Set-Status "Searching web results and suggestions..." -Busy
        $suggestions = @(Get-GoogleSuggestions -Query $query)
        if ($suggestions.Count -eq 0) {
            $suggestions = @(
                "$query latest",
                "$query meaning",
                "$query examples",
                "$query tutorial"
            )
        }
        Render-Suggestions -Suggestions $suggestions

        $Script:LastResults = @(Get-WebResults -Query $query)
        Render-Results -Results $Script:LastResults
        Set-Status "Search complete. Press AI Answer for a summarized answer and refined suggestions."
    }
    catch {
        Set-Status "Search failed: $($_.Exception.Message)"
    }
    finally {
        Set-ControlsEnabled $true
    }
}

function Start-AIAnswer {
    $query = Get-Query
    if ([string]::IsNullOrWhiteSpace($query)) {
        Set-Status "Type a search first."
        return
    }

    try {
        Set-ControlsEnabled $false
        Set-Status "Asking AI..." -Busy
        if (-not $Script:LastResults -or $Script:LastResults.Count -eq 0) {
            $Script:LastResults = @(Get-WebResults -Query $query)
            Render-Results -Results $Script:LastResults
        }

        $AiAnswerText.Text = Get-AIAnswer -Query $query -Results $Script:LastResults
        Set-Status "AI answer ready."
    }
    catch {
        $AiAnswerText.Text = "AI answer failed.`r`n`r`n$($_.Exception.Message)"
        Set-Status "AI answer failed."
    }
    finally {
        Set-ControlsEnabled $true
    }
}

function Open-CurrentSearch {
    param([ValidateSet("Google", "Bing", "DuckDuckGo")][string]$Engine)

    $query = Get-Query
    if ([string]::IsNullOrWhiteSpace($query)) {
        Set-Status "Type a search first."
        return
    }
    Open-Url -Url (ConvertTo-SearchUrl -Engine $Engine -Query $query)
}

$SearchButton.Add_Click({ Start-Search })
$AiButton.Add_Click({ Start-AIAnswer })
$ClearButton.Add_Click({
    $QueryBox.Text = ""
    $ResultsPanel.Children.Clear()
    $SuggestionsPanel.Children.Clear()
    $AiAnswerText.Text = "Search for something, then press AI Answer. GooglLite will use the available snippets plus the OpenAI API to answer and suggest better searches."
    Set-Status "Ready"
})
$OpenGoogleButton.Add_Click({ Open-CurrentSearch -Engine "Google" })
$OpenBingButton.Add_Click({ Open-CurrentSearch -Engine "Bing" })
$OpenDuckButton.Add_Click({ Open-CurrentSearch -Engine "DuckDuckGo" })
$QueryBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-Search
    }
})

if (Get-EnvSetting -Name "OPENAI_API_KEY") {
    $KeyStatusText.Text = "AI ready"
    $KeyStatusText.Foreground = Get-ColorBrush "#188038"
}
else {
    $KeyStatusText.Text = "AI key missing"
    $KeyStatusText.Foreground = Get-ColorBrush "#EA4335"
}

$QueryBox.Focus() | Out-Null
$window.ShowDialog() | Out-Null

