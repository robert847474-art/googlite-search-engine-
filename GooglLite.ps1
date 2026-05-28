param(
    [switch]$SelfTest,
    [switch]$SmokeTest
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Script:WorkspaceDir = Split-Path -Parent $Script:AppDir
$Script:DataDir = Join-Path $env:APPDATA "GooglLite"
$Script:CustomerStorePath = Join-Path $Script:DataDir "customers.json"
$Script:UserAgent = "GooglLite/2.0 (+local Windows app)"
$Script:OpenAIModel = "gpt-4.1-mini"
$Script:CurrentCustomer = $null
$Script:AccentBrush = $null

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

function Get-ColorBrush {
    param([Parameter(Mandatory = $true)][string]$Color)
    return New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($Color))
}

function Get-AccentColor {
    param([string]$Name)

    switch ($Name) {
        "Red" { "#EA4335" }
        "Yellow" { "#FBBC05" }
        "Green" { "#34A853" }
        default { "#4285F4" }
    }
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

function Ensure-CustomerStore {
    if (-not (Test-Path -LiteralPath $Script:DataDir)) {
        New-Item -ItemType Directory -Path $Script:DataDir -Force | Out-Null
    }

    if (-not (Test-Path -LiteralPath $Script:CustomerStorePath)) {
        @{ customers = @() } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:CustomerStorePath -Encoding UTF8
    }
}

function Load-CustomerStore {
    Ensure-CustomerStore

    $raw = Get-Content -LiteralPath $Script:CustomerStorePath -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject]@{ customers = @() }
    }

    try {
        $store = $raw | ConvertFrom-Json
        if ($null -eq $store.customers) {
            $store | Add-Member -MemberType NoteProperty -Name customers -Value @()
        }
        return $store
    }
    catch {
        $backup = "$Script:CustomerStorePath.bak"
        Copy-Item -LiteralPath $Script:CustomerStorePath -Destination $backup -Force
        @{ customers = @() } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:CustomerStorePath -Encoding UTF8
        return [pscustomobject]@{ customers = @() }
    }
}

function Save-CustomerStore {
    param([Parameter(Mandatory = $true)]$Store)

    Ensure-CustomerStore
    $Store | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $Script:CustomerStorePath -Encoding UTF8
}

function Normalize-Username {
    param([string]$Username)
    return ([string]$Username).Trim().ToLowerInvariant()
}

function Get-DefaultPreferences {
    param([string]$DisplayName = "")

    return [pscustomobject]@{
        DisplayName = $DisplayName
        AnswerStyle = "Balanced"
        DetailLevel = "Medium"
        Tone = "Friendly"
        AccentColor = "Blue"
        IncludeActionItems = $true
    }
}

function Get-CustomerPreferences {
    param([Parameter(Mandatory = $true)]$Customer)

    if ($null -eq $Customer.preferences) {
        return Get-DefaultPreferences -DisplayName $Customer.displayName
    }

    $defaults = Get-DefaultPreferences -DisplayName $Customer.displayName
    foreach ($property in @("DisplayName", "AnswerStyle", "DetailLevel", "Tone", "AccentColor", "IncludeActionItems")) {
        if ($null -eq $Customer.preferences.$property) {
            $Customer.preferences | Add-Member -MemberType NoteProperty -Name $property -Value $defaults.$property
        }
    }

    return $Customer.preferences
}

function New-RandomBytes {
    param([int]$Length)

    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }
    return $bytes
}

function New-PasswordHash {
    param(
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][byte[]]$Salt
    )

    $derive = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($Password, $Salt, 100000)
    try {
        return [Convert]::ToBase64String($derive.GetBytes(32))
    }
    finally {
        $derive.Dispose()
    }
}

function New-Customer {
    param(
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [Parameter(Mandatory = $true)][string]$Username,
        [Parameter(Mandatory = $true)][string]$Password
    )

    $displayName = $DisplayName.Trim()
    $username = Normalize-Username $Username

    if ($displayName.Length -lt 2) {
        throw "Enter a display name with at least 2 characters."
    }
    if ($username -notmatch "^[a-z0-9._-]{3,32}$") {
        throw "Username must be 3-32 characters and use letters, numbers, dots, dashes, or underscores."
    }
    if ($Password.Length -lt 6) {
        throw "Password must be at least 6 characters."
    }

    $store = Load-CustomerStore
    $existing = @($store.customers | Where-Object { $_.username -eq $username })
    if ($existing.Count -gt 0) {
        throw "That username already exists."
    }

    $salt = New-RandomBytes -Length 16
    $customer = [pscustomobject]@{
        username = $username
        displayName = $displayName
        salt = [Convert]::ToBase64String($salt)
        passwordHash = New-PasswordHash -Password $Password -Salt $salt
        createdAt = (Get-Date).ToString("o")
        preferences = Get-DefaultPreferences -DisplayName $displayName
    }

    $customers = New-Object System.Collections.ArrayList
    foreach ($item in @($store.customers)) {
        [void]$customers.Add($item)
    }
    [void]$customers.Add($customer)
    $store.customers = @($customers)
    Save-CustomerStore -Store $store

    return $customer
}

function Test-CustomerPassword {
    param(
        [Parameter(Mandatory = $true)]$Customer,
        [Parameter(Mandatory = $true)][string]$Password
    )

    $salt = [Convert]::FromBase64String([string]$Customer.salt)
    $hash = New-PasswordHash -Password $Password -Salt $salt
    return [string]::Equals($hash, [string]$Customer.passwordHash, [System.StringComparison]::Ordinal)
}

function Get-Customer {
    param([Parameter(Mandatory = $true)][string]$Username)

    $username = Normalize-Username $Username
    $store = Load-CustomerStore
    $matches = @($store.customers | Where-Object { $_.username -eq $username })
    if ($matches.Count -eq 0) {
        return $null
    }

    return $matches[0]
}

function Save-CustomerPreferences {
    param(
        [Parameter(Mandatory = $true)][string]$Username,
        [Parameter(Mandatory = $true)]$Preferences
    )

    $username = Normalize-Username $Username
    $store = Load-CustomerStore
    foreach ($customer in @($store.customers)) {
        if ($customer.username -eq $username) {
            $customer.displayName = $Preferences.DisplayName
            $customer.preferences = $Preferences
            Save-CustomerStore -Store $store
            return $customer
        }
    }

    throw "Customer was not found."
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
        [int]$MaxTokens = 800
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
        [Parameter(Mandatory = $true)]$Preferences
    )

    $actionItemLine = if ($Preferences.IncludeActionItems) {
        "Include a short Next actions section when practical."
    }
    else {
        "Do not include a Next actions section."
    }

    $prompt = @"
You are GooglLite, an AI-only Windows search assistant.
Do not fetch or summarize web results. Do not mention Google, Bing, or DuckDuckGo.
Answer from your model knowledge and clearly say when the topic may need live verification.
Personalize lightly for the customer named "$($Preferences.DisplayName)".

Customer customization:
- Answer style: $($Preferences.AnswerStyle)
- Detail level: $($Preferences.DetailLevel)
- Tone: $($Preferences.Tone)
- $actionItemLine

Format:
1. Answer
2. AI suggested searches

The "AI suggested searches" section must contain 4 refined search prompts or follow-up questions.

Customer query:
$Query
"@

    Invoke-OpenAIText -Prompt $prompt -MaxTokens 900
}

if ($SelfTest) {
    Add-Type -AssemblyName PresentationFramework
    $null = Get-ColorBrush "#4285F4"
    $salt = New-RandomBytes -Length 16
    $hashOne = New-PasswordHash -Password "sample-pass" -Salt $salt
    $hashTwo = New-PasswordHash -Password "sample-pass" -Salt $salt
    if ($hashOne -ne $hashTwo) {
        throw "Password hashing self-test failed."
    }

    $prefs = Get-DefaultPreferences -DisplayName "Customer"
    $keyStatus = if (Get-EnvSetting -Name "OPENAI_API_KEY") { "present" } else { "missing" }
    [pscustomobject]@{
        SelfTest = "passed"
        ApiKey = $keyStatus
        Model = $Script:OpenAIModel
        HasLocalAuth = $true
        DefaultTone = $prefs.Tone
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
        MinWidth="900" MinHeight="640"
        WindowStartupLocation="CenterScreen"
        Background="#f8fbff"
        FontFamily="Segoe UI">
    <Grid Margin="24">
        <Grid.RowDefinitions>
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

        <Grid Grid.Row="1">
            <Border Name="AuthPanel" CornerRadius="8" Background="#ffffff" BorderBrush="#e6e9ef" BorderThickness="1" Padding="26" MaxWidth="980" HorizontalAlignment="Center" VerticalAlignment="Center">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="1*"/>
                        <ColumnDefinition Width="1*"/>
                    </Grid.ColumnDefinitions>

                    <StackPanel Grid.Column="0" Margin="0,0,26,0">
                        <TextBlock Text="Log in" FontSize="26" FontWeight="SemiBold" Foreground="#202124" Margin="0,0,0,6"/>
                        <TextBlock Text="Open your customer workspace." FontSize="14" Foreground="#5f6368" Margin="0,0,0,18"/>
                        <TextBlock Text="Username" FontSize="12" Foreground="#5f6368"/>
                        <TextBox Name="LoginUsernameBox" FontSize="15" Padding="10" Margin="0,5,0,12"/>
                        <TextBlock Text="Password" FontSize="12" Foreground="#5f6368"/>
                        <PasswordBox Name="LoginPasswordBox" FontSize="15" Padding="10" Margin="0,5,0,16"/>
                        <Button Name="LoginButton" Content="Log in" Padding="16,10" Background="#4285F4" Foreground="White" BorderBrush="#4285F4" FontWeight="SemiBold"/>
                    </StackPanel>

                    <Border Grid.Column="1" BorderBrush="#edf0f5" BorderThickness="1,0,0,0" Padding="26,0,0,0">
                        <StackPanel>
                            <TextBlock Text="Sign up" FontSize="26" FontWeight="SemiBold" Foreground="#202124" Margin="0,0,0,6"/>
                            <TextBlock Text="Create a local customer account." FontSize="14" Foreground="#5f6368" Margin="0,0,0,18"/>
                            <TextBlock Text="Display name" FontSize="12" Foreground="#5f6368"/>
                            <TextBox Name="SignupNameBox" FontSize="15" Padding="10" Margin="0,5,0,10"/>
                            <TextBlock Text="Username" FontSize="12" Foreground="#5f6368"/>
                            <TextBox Name="SignupUsernameBox" FontSize="15" Padding="10" Margin="0,5,0,10"/>
                            <TextBlock Text="Password" FontSize="12" Foreground="#5f6368"/>
                            <PasswordBox Name="SignupPasswordBox" FontSize="15" Padding="10" Margin="0,5,0,10"/>
                            <TextBlock Text="Confirm password" FontSize="12" Foreground="#5f6368"/>
                            <PasswordBox Name="SignupConfirmBox" FontSize="15" Padding="10" Margin="0,5,0,16"/>
                            <Button Name="SignupButton" Content="Create account" Padding="16,10" Background="#34A853" Foreground="White" BorderBrush="#34A853" FontWeight="SemiBold"/>
                        </StackPanel>
                    </Border>
                </Grid>
            </Border>

            <Grid Name="AppPanel" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <DockPanel Grid.Row="0" Margin="0,0,0,12">
                    <StackPanel DockPanel.Dock="Left">
                        <TextBlock Name="WelcomeText" Text="Welcome" FontSize="22" FontWeight="SemiBold" Foreground="#202124"/>
                        <TextBlock Text="AI-only search answers, personalized for this customer." FontSize="13" Foreground="#5f6368"/>
                    </StackPanel>
                    <Button Name="LogoutButton" DockPanel.Dock="Right" Content="Log out" Padding="12,7" Background="#ffffff" Foreground="#5f6368" BorderBrush="#dfe4ea"/>
                </DockPanel>

                <Border Grid.Row="1" CornerRadius="24" Background="#ffffff" BorderBrush="#dfe4ea" BorderThickness="1" Padding="10" Margin="0,0,0,14">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBox Name="QueryBox" Grid.Column="0" BorderThickness="0" FontSize="18" Padding="16,10" VerticalContentAlignment="Center" Background="Transparent"/>
                        <Button Name="AskButton" Grid.Column="1" Content="Ask AI" Padding="20,10" Margin="8,0,0,0" Background="#4285F4" Foreground="White" BorderBrush="#4285F4" FontWeight="SemiBold"/>
                        <Button Name="ClearButton" Grid.Column="2" Content="Clear" Padding="16,10" Margin="8,0,0,0" Background="#ffffff" Foreground="#5f6368" BorderBrush="#dfe4ea"/>
                    </Grid>
                </Border>

                <Grid Grid.Row="2">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="1.35*"/>
                        <ColumnDefinition Width="0.65*"/>
                    </Grid.ColumnDefinitions>

                    <Border Grid.Column="0" CornerRadius="8" Background="#ffffff" BorderBrush="#e6e9ef" BorderThickness="1" Padding="18" Margin="0,0,12,0">
                        <DockPanel>
                            <TextBlock Text="AI suggested answer" FontSize="18" FontWeight="SemiBold" Foreground="#202124" Margin="0,0,0,12" DockPanel.Dock="Top"/>
                            <ScrollViewer VerticalScrollBarVisibility="Auto">
                                <TextBlock Name="AiAnswerText" Text="Ask a question to get an AI-only answer and suggested follow-up searches. No web results will be shown." FontSize="15" LineHeight="22" TextWrapping="Wrap" Foreground="#3c4043"/>
                            </ScrollViewer>
                        </DockPanel>
                    </Border>

                    <Border Grid.Column="1" CornerRadius="8" Background="#ffffff" BorderBrush="#e6e9ef" BorderThickness="1" Padding="18">
                        <StackPanel>
                            <TextBlock Text="Customer customise" FontSize="18" FontWeight="SemiBold" Foreground="#202124" Margin="0,0,0,12"/>
                            <TextBlock Text="Display name" FontSize="12" Foreground="#5f6368"/>
                            <TextBox Name="DisplayNameBox" FontSize="14" Padding="9" Margin="0,5,0,10"/>

                            <TextBlock Text="Answer style" FontSize="12" Foreground="#5f6368"/>
                            <ComboBox Name="AnswerStyleBox" FontSize="14" Padding="6" Margin="0,5,0,10">
                                <ComboBoxItem Content="Balanced"/>
                                <ComboBoxItem Content="Simple"/>
                                <ComboBoxItem Content="Detailed"/>
                                <ComboBoxItem Content="Step-by-step"/>
                            </ComboBox>

                            <TextBlock Text="Detail level" FontSize="12" Foreground="#5f6368"/>
                            <ComboBox Name="DetailLevelBox" FontSize="14" Padding="6" Margin="0,5,0,10">
                                <ComboBoxItem Content="Short"/>
                                <ComboBoxItem Content="Medium"/>
                                <ComboBoxItem Content="Deep"/>
                            </ComboBox>

                            <TextBlock Text="Tone" FontSize="12" Foreground="#5f6368"/>
                            <ComboBox Name="ToneBox" FontSize="14" Padding="6" Margin="0,5,0,10">
                                <ComboBoxItem Content="Friendly"/>
                                <ComboBoxItem Content="Professional"/>
                                <ComboBoxItem Content="Direct"/>
                                <ComboBoxItem Content="Curious"/>
                            </ComboBox>

                            <TextBlock Text="Accent colour" FontSize="12" Foreground="#5f6368"/>
                            <ComboBox Name="AccentColorBox" FontSize="14" Padding="6" Margin="0,5,0,12">
                                <ComboBoxItem Content="Blue"/>
                                <ComboBoxItem Content="Red"/>
                                <ComboBoxItem Content="Yellow"/>
                                <ComboBoxItem Content="Green"/>
                            </ComboBox>

                            <CheckBox Name="ActionItemsCheck" Content="Include next actions" FontSize="14" Foreground="#3c4043" Margin="0,0,0,14"/>
                            <Button Name="SavePrefsButton" Content="Save customise options" Padding="14,9" Background="#34A853" Foreground="White" BorderBrush="#34A853" FontWeight="SemiBold"/>
                        </StackPanel>
                    </Border>
                </Grid>
            </Grid>
        </Grid>

        <DockPanel Grid.Row="2" Margin="0,12,0,0">
            <TextBlock Name="StatusText" DockPanel.Dock="Left" Text="Ready" FontSize="12" Foreground="#5f6368"/>
            <TextBlock DockPanel.Dock="Right" Text="GooglLite 2.0" FontSize="12" Foreground="#5f6368"/>
        </DockPanel>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

$AuthPanel = $window.FindName("AuthPanel")
$AppPanel = $window.FindName("AppPanel")
$KeyStatusText = $window.FindName("KeyStatusText")
$StatusText = $window.FindName("StatusText")
$LoginUsernameBox = $window.FindName("LoginUsernameBox")
$LoginPasswordBox = $window.FindName("LoginPasswordBox")
$LoginButton = $window.FindName("LoginButton")
$SignupNameBox = $window.FindName("SignupNameBox")
$SignupUsernameBox = $window.FindName("SignupUsernameBox")
$SignupPasswordBox = $window.FindName("SignupPasswordBox")
$SignupConfirmBox = $window.FindName("SignupConfirmBox")
$SignupButton = $window.FindName("SignupButton")
$WelcomeText = $window.FindName("WelcomeText")
$LogoutButton = $window.FindName("LogoutButton")
$QueryBox = $window.FindName("QueryBox")
$AskButton = $window.FindName("AskButton")
$ClearButton = $window.FindName("ClearButton")
$AiAnswerText = $window.FindName("AiAnswerText")
$DisplayNameBox = $window.FindName("DisplayNameBox")
$AnswerStyleBox = $window.FindName("AnswerStyleBox")
$DetailLevelBox = $window.FindName("DetailLevelBox")
$ToneBox = $window.FindName("ToneBox")
$AccentColorBox = $window.FindName("AccentColorBox")
$ActionItemsCheck = $window.FindName("ActionItemsCheck")
$SavePrefsButton = $window.FindName("SavePrefsButton")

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
    $AskButton.IsEnabled = $Enabled
    $QueryBox.IsEnabled = $Enabled
    $SavePrefsButton.IsEnabled = $Enabled
    $LogoutButton.IsEnabled = $Enabled
}

function Get-ComboText {
    param([Parameter(Mandatory = $true)]$ComboBox)

    if ($null -eq $ComboBox.SelectedItem) {
        return ""
    }
    return [string]$ComboBox.SelectedItem.Content
}

function Set-ComboText {
    param(
        [Parameter(Mandatory = $true)]$ComboBox,
        [Parameter(Mandatory = $true)][string]$Text
    )

    foreach ($item in @($ComboBox.Items)) {
        if ([string]$item.Content -eq $Text) {
            $ComboBox.SelectedItem = $item
            return
        }
    }
    $ComboBox.SelectedIndex = 0
}

function Get-PreferencesFromForm {
    return [pscustomobject]@{
        DisplayName = ([string]$DisplayNameBox.Text).Trim()
        AnswerStyle = Get-ComboText -ComboBox $AnswerStyleBox
        DetailLevel = Get-ComboText -ComboBox $DetailLevelBox
        Tone = Get-ComboText -ComboBox $ToneBox
        AccentColor = Get-ComboText -ComboBox $AccentColorBox
        IncludeActionItems = [bool]$ActionItemsCheck.IsChecked
    }
}

function Apply-Theme {
    param([string]$AccentColor)

    $Script:AccentBrush = Get-ColorBrush (Get-AccentColor -Name $AccentColor)
    $AskButton.Background = $Script:AccentBrush
    $AskButton.BorderBrush = $Script:AccentBrush
    $WelcomeText.Foreground = $Script:AccentBrush
}

function Load-PreferenceForm {
    param([Parameter(Mandatory = $true)]$Customer)

    $prefs = Get-CustomerPreferences -Customer $Customer
    $DisplayNameBox.Text = [string]$prefs.DisplayName
    Set-ComboText -ComboBox $AnswerStyleBox -Text ([string]$prefs.AnswerStyle)
    Set-ComboText -ComboBox $DetailLevelBox -Text ([string]$prefs.DetailLevel)
    Set-ComboText -ComboBox $ToneBox -Text ([string]$prefs.Tone)
    Set-ComboText -ComboBox $AccentColorBox -Text ([string]$prefs.AccentColor)
    $ActionItemsCheck.IsChecked = [bool]$prefs.IncludeActionItems
    Apply-Theme -AccentColor ([string]$prefs.AccentColor)
}

function Show-App {
    param([Parameter(Mandatory = $true)]$Customer)

    $Script:CurrentCustomer = $Customer
    Load-PreferenceForm -Customer $Customer
    $WelcomeText.Text = "Welcome, $($Customer.displayName)"
    $AiAnswerText.Text = "Ask a question to get an AI-only answer and suggested follow-up searches. No web results will be shown."
    $AuthPanel.Visibility = "Collapsed"
    $AppPanel.Visibility = "Visible"
    Set-Status "Logged in as $($Customer.username)."
    $QueryBox.Focus() | Out-Null
}

function Show-Auth {
    $Script:CurrentCustomer = $null
    $LoginPasswordBox.Clear()
    $SignupPasswordBox.Clear()
    $SignupConfirmBox.Clear()
    $AuthPanel.Visibility = "Visible"
    $AppPanel.Visibility = "Collapsed"
    Set-Status "Ready"
    $LoginUsernameBox.Focus() | Out-Null
}

function Start-Login {
    try {
        $customer = Get-Customer -Username $LoginUsernameBox.Text
        if ($null -eq $customer -or -not (Test-CustomerPassword -Customer $customer -Password $LoginPasswordBox.Password)) {
            throw "Username or password is incorrect."
        }
        Show-App -Customer $customer
    }
    catch {
        Set-Status "Login failed: $($_.Exception.Message)"
    }
}

function Start-Signup {
    try {
        if ($SignupPasswordBox.Password -ne $SignupConfirmBox.Password) {
            throw "Passwords do not match."
        }
        $customer = New-Customer -DisplayName $SignupNameBox.Text -Username $SignupUsernameBox.Text -Password $SignupPasswordBox.Password
        $LoginUsernameBox.Text = $customer.username
        Show-App -Customer $customer
    }
    catch {
        Set-Status "Sign up failed: $($_.Exception.Message)"
    }
}

function Save-PreferencesFromForm {
    try {
        if ($null -eq $Script:CurrentCustomer) {
            throw "Log in first."
        }

        $prefs = Get-PreferencesFromForm
        if ([string]::IsNullOrWhiteSpace($prefs.DisplayName) -or $prefs.DisplayName.Length -lt 2) {
            throw "Display name must be at least 2 characters."
        }
        if ([string]::IsNullOrWhiteSpace($prefs.AccentColor)) {
            $prefs.AccentColor = "Blue"
        }

        $updated = Save-CustomerPreferences -Username $Script:CurrentCustomer.username -Preferences $prefs
        $Script:CurrentCustomer = $updated
        $WelcomeText.Text = "Welcome, $($updated.displayName)"
        Apply-Theme -AccentColor $prefs.AccentColor
        Set-Status "Customise options saved."
    }
    catch {
        Set-Status "Could not save customise options: $($_.Exception.Message)"
    }
}

function Start-AIAnswer {
    $query = ([string]$QueryBox.Text).Trim()
    if ([string]::IsNullOrWhiteSpace($query)) {
        Set-Status "Type a question first."
        return
    }
    if ($null -eq $Script:CurrentCustomer) {
        Set-Status "Log in first."
        return
    }

    try {
        Save-PreferencesFromForm
        Set-ControlsEnabled $false
        Set-Status "Creating AI suggested answer..." -Busy
        $prefs = Get-CustomerPreferences -Customer $Script:CurrentCustomer
        $AiAnswerText.Text = Get-AIAnswer -Query $query -Preferences $prefs
        Set-Status "AI suggested answer ready."
    }
    catch {
        $AiAnswerText.Text = "AI answer failed.`r`n`r`n$($_.Exception.Message)"
        Set-Status "AI answer failed."
    }
    finally {
        Set-ControlsEnabled $true
    }
}

$LoginButton.Add_Click({ Start-Login })
$SignupButton.Add_Click({ Start-Signup })
$LogoutButton.Add_Click({ Show-Auth })
$AskButton.Add_Click({ Start-AIAnswer })
$ClearButton.Add_Click({
    $QueryBox.Text = ""
    $AiAnswerText.Text = "Ask a question to get an AI-only answer and suggested follow-up searches. No web results will be shown."
    Set-Status "Ready"
})
$SavePrefsButton.Add_Click({ Save-PreferencesFromForm })
$AccentColorBox.Add_SelectionChanged({
    $accent = Get-ComboText -ComboBox $AccentColorBox
    if (-not [string]::IsNullOrWhiteSpace($accent)) {
        Apply-Theme -AccentColor $accent
    }
})
$QueryBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-AIAnswer
    }
})
$LoginPasswordBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-Login
    }
})
$SignupConfirmBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-Signup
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

Ensure-CustomerStore
Set-ComboText -ComboBox $AnswerStyleBox -Text "Balanced"
Set-ComboText -ComboBox $DetailLevelBox -Text "Medium"
Set-ComboText -ComboBox $ToneBox -Text "Friendly"
Set-ComboText -ComboBox $AccentColorBox -Text "Blue"
$ActionItemsCheck.IsChecked = $true
Show-Auth

if ($SmokeTest) {
    [pscustomobject]@{
        SmokeTest = "passed"
        AuthPanelLoaded = ($null -ne $AuthPanel)
        AppPanelLoaded = ($null -ne $AppPanel)
        AskButtonLoaded = ($null -ne $AskButton)
        CustomerStore = $Script:CustomerStorePath
    } | ConvertTo-Json
    return
}

$window.ShowDialog() | Out-Null
