# The automatic notification is a non-activating window. Only a button click can request installation.
function Show-ForkPrompt([string]$Title, [string]$Description, [string]$Action,
                         [string]$Details, [string]$Link, [switch]$Manual, [switch]$Preview) {
    Add-Type -AssemblyName PresentationFramework
    $markup = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
  Width="412" SizeToContent="Height" WindowStyle="None" ResizeMode="NoResize"
  Background="Transparent" AllowsTransparency="True" ShowActivated="False" ShowInTaskbar="False"
  Title="WinRust" FontFamily="Segoe UI" Foreground="#F6F7F9" UseLayoutRounding="True">
 <Window.Resources>
  <Style TargetType="Button">
   <Setter Property="Cursor" Value="Hand"/>
   <Setter Property="FontWeight" Value="SemiBold"/>
   <Setter Property="FontSize" Value="13"/>
   <Setter Property="Padding" Value="16,8"/>
   <Setter Property="Template">
    <Setter.Value>
     <ControlTemplate TargetType="Button">
      <Border Name="Surface" CornerRadius="7" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
       <ContentPresenter VerticalAlignment="Center" HorizontalAlignment="Center"/>
      </Border>
      <ControlTemplate.Triggers>
       <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Opacity" Value=".84"/></Trigger>
       <Trigger Property="IsPressed" Value="True"><Setter TargetName="Surface" Property="Opacity" Value=".65"/></Trigger>
      </ControlTemplate.Triggers>
     </ControlTemplate>
    </Setter.Value>
   </Setter>
  </Style>
 </Window.Resources>
 <Border CornerRadius="14" Background="#202226" BorderThickness="1" BorderBrush="#46494E" Padding="21,16,21,20">
  <StackPanel>
   <DockPanel LastChildFill="True">
    <Button Name="Close" DockPanel.Dock="Right" FontFamily="Segoe MDL2 Assets" FontSize="12"
      Content="&#xE711;" Background="Transparent" Foreground="#CBCED4" Padding="7" ToolTip="Закрыть"/>
    <TextBlock DockPanel.Dock="Left" VerticalAlignment="Center" FontFamily="Segoe MDL2 Assets"
      Foreground="#71C5FF" FontSize="16" Text="&#xE895;" Margin="0,0,9,0"/>
    <TextBlock VerticalAlignment="Center" FontSize="13" Foreground="#C5C9D0" Text="WinRust  ·  Xopoko"/>
   </DockPanel>
   <TextBlock Name="Heading" Margin="0,12,0,6" FontSize="21" FontWeight="SemiBold" TextWrapping="Wrap"/>
   <TextBlock Name="Body" TextWrapping="Wrap" FontSize="14" LineHeight="20" Foreground="#D6D9DF"/>
   <TextBlock Name="Notes" TextWrapping="Wrap" Margin="0,11,0,0" FontSize="13" LineHeight="19" Foreground="#B8BEC8"/>
   <Button Name="Changes" Content="Что изменилось  ↗" HorizontalAlignment="Left" Margin="0,11,0,0"
      Background="Transparent" Foreground="#85CEFF" Padding="0,2"/>
   <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,19,0,0">
    <Button Name="Later" Background="#373A40" Foreground="#F5F5F6" Content="Позже" Margin="0,0,9,0"/>
    <Button Name="Accept" Background="#83CEFF" Foreground="#102334"/>
   </StackPanel>
  </StackPanel>
 </Border>
</Window>
"@
    $window = [Windows.Markup.XamlReader]::Parse($markup)
    $window.FindName('Heading').Text = $Title
    $window.FindName('Body').Text = $Description
    $window.FindName('Notes').Text = $Details
    if (!$Details) { $window.FindName('Notes').Visibility = 'Collapsed' }
    $window.FindName('Accept').Content = $Action
    if (!$Link) { $window.FindName('Changes').Visibility = 'Collapsed' }
    if ($Action -ne 'Установить') { $window.FindName('Later').Visibility = 'Collapsed' }
    if ($Preview) { return $window }
    $choice = @{ Value='later' }
    $window.FindName('Accept').Add_Click({ $choice.Value='accept'; $window.Close() })
    $window.FindName('Later').Add_Click({ $window.Close() })
    $window.FindName('Close').Add_Click({ $window.Close() })
    $window.Add_KeyDown({ if ($_.Key -eq 'Escape') { $window.Close() } })
    $window.FindName('Changes').Add_Click({
        if ($Link -cmatch '^https://github\.com/Xopoko/WinRust/compare/[a-f0-9]{40}\.\.\.[a-f0-9]{40}$') {
            $uri = [Diagnostics.ProcessStartInfo]::new($Link)
            $uri.UseShellExecute = $true
            $null = [Diagnostics.Process]::Start($uri)
        }
    })
    $area = [Windows.SystemParameters]::WorkArea
    $window.Content.Measure([Windows.Size]::new($window.Width, $area.Height))
    $window.Left = $area.Right - $window.Width - 18
    $window.Top = [Math]::Max($area.Top, $area.Bottom - $window.Content.DesiredSize.Height - 18)
    $window.Topmost = $true
    $window.ShowActivated = [bool]$Manual
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromSeconds(90)
    $timer.Add_Tick({ if (!$window.IsMouseOver) { $window.Close() } })
    if (!$Manual) { $timer.Start() }
    $frame = [Windows.Threading.DispatcherFrame]::new()
    $window.Add_Closed({ $frame.Continue = $false })
    try {
        $window.Show()
        [Windows.Threading.Dispatcher]::PushFrame($frame)
    } finally { $timer.Stop() }
    return $choice.Value
}
