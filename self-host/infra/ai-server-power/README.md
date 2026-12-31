# AI server power

Optional. Turns the [AI server](../hindsight/docs/hindsight-server-build-03.md) off at night once nobody is using it, and back on in the morning. It runs on the AI server itself, not on the host with the Compose stacks, and nothing deploys it: you install it by hand.

| When (Malaysia time) | What happens |
|---|---|
| 01:00 to 06:50, every 10 minutes | Powers off if the server has not been used for 30 minutes. Otherwise it stays on until the next check. |
| Every shutdown, also one by hand | Sets the hardware clock's alarm for the next 08:00 |
| 08:00 | The alarm turns the server on |
| 08:05 | A Windows PC on the same network sends a wake signal, in case the alarm didn't work (optional) |

It counts as used when, in the last 30 minutes, a model answered a request or someone used a terminal. It also stays on while the processor is busy, a package is being installed, or it can't tell. If the alarm can't be set, it doesn't power off.

While the server is off, Hindsight [keeps working in a reduced way](../hindsight/README.md#what-this-runs). Anything else that uses its models through LiteLLM gets an error.

## BIOS settings (AI server)

The names differ per board, so these are what to look for:

| Look for | Set to | Needed for |
|---|---|---|
| Restore AC Power Loss, AC Back, State After G3 | Power On, S0 | Turning on when the power returns. |
| ErP, EuP, Deep Sleep | Disabled | Everything below: it cuts the standby power that waking needs |
| Wake on LAN, Power On By PCI-E | Enabled | The wake signal |
| RTC Alarm, Power On By RTC | Disabled, or controlled by the OS | A fixed time set here can override the alarm |

After a power cut in the night, the server turns on, finds nobody using it, and powers off again about 30 minutes later.

## Install

On the AI server:

```bash
sudo apt install ethtool
curl -fsSL -o ai-server-power.sh https://raw.githubusercontent.com/yizhe1997/systems-playground/main/self-host/infra/ai-server-power/ai-server-power.sh
sudo bash ai-server-power.sh install
```

It ends with the time of the next check and the network card's address, which the backup wake needs. `Wake-on g` means the card accepts the wake signal. To update, run the same commands again. The times and limits are at the top of the script.

Check what it thinks right now. This changes nothing:

```bash
sudo ai-server-power status
```

It should name a model service soon after a request, and say `Not in use` after 30 quiet minutes with no terminal used. The terminal you run it in counts as used, so to see the second answer, look at the log of a night check instead.

Then test the alarm. **This turns the server off at once.** It should come back by itself after 5 minutes:

```bash
sudo ai-server-power trial
```

## Backup wake

Do this on a Windows PC that is always on and on the same network. WSL can't send the signal: its network is separate from the LAN. In an **elevated** PowerShell, fill in the first two lines. The broadcast address is usually the server's address with `255` as the last number.

```powershell
$mac = '<MAC, like aa:bb:cc:dd:ee:ff>'
$broadcast = '<BROADCAST, like 192.168.1.255>'
$send = @'
$m = [byte[]]('<MAC>' -split ':' | ForEach-Object { [Convert]::ToByte($_, 16) }); $u = New-Object Net.Sockets.UdpClient; $u.EnableBroadcast = $true; [void]$u.Send([byte[]]((,0xFF * 6) + $m * 16), 102, '<BROADCAST>', 9)
'@
$send = $send.Replace('<MAC>', $mac).Replace('<BROADCAST>', $broadcast)
$action = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -Command $send"
$trigger = New-ScheduledTaskTrigger -Daily -At 08:05
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries
Register-ScheduledTask -TaskName "Wake AI Server" -Action $action -Trigger $trigger -Settings $settings -User SYSTEM -Force
```

To test it, turn the AI server off, wait a minute, and run:

```powershell
Start-ScheduledTask "Wake AI Server"
```

The same command turns the server on at any other time.

## Everyday use

```bash
journalctl -u ai-server-power-check -n 20              # why it stayed on, or when it went off
sudo systemctl stop ai-server-power-check.timer        # stay on tonight; the next boot starts the timer again
sudo systemctl disable --now ai-server-power-check.timer   # stop turning off at night
```
