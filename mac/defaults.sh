#!/usr/bin/env bash
# macOS settings. Rerunnable; replaces the Dock; some need a logout.
# To find a key: dump-defaults.py >a.json, change it, >b.json, diff.
set -e -u -o pipefail

main() {
  if [[ "$OSTYPE" != darwin* ]]; then
    echo "defaults.sh: macOS only" >&2
    exit 1
  fi

  # Quit System Settings: if open, it may overwrite these with what it shows
  osascript -e 'tell application "System Settings" to quit' 2>/dev/null || true

  defaults_locale
  defaults_keyboard
  defaults_shortcuts
  defaults_mouse
  defaults_menubar
  defaults_dock
  defaults_desktop
  defaults_finder
  defaults_privacy
  defaults_apps

  # Apply: keyboard shortcuts without logging out, then restart what shows them
  /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u 2>/dev/null || true
  killall Dock Finder SystemUIServer ControlCenter 2>/dev/null || true
  echo "Done. Some settings need a logout to take effect."
}

# fda_write DOMAIN KEY...: defaults write for domains that need Full Disk
# Access for the terminal (com.apple.universalaccess): on failure warns, goes on
fda_write() {
  defaults write "$@" ||
    echo "Skipped $1 $2: needs Full Disk Access for the terminal" >&2
}

defaults_locale() {
  defaults write NSGlobalDomain AppleLanguages -array en-TW ru zh-Hant-TW
  defaults write NSGlobalDomain AppleLocale -string en_TW
  defaults write NSGlobalDomain AppleMetricUnits -bool true
  defaults write NSGlobalDomain AppleMeasurementUnits -string Centimeters
  defaults write NSGlobalDomain AppleTemperatureUnit -string Celsius
}

defaults_keyboard() {
  # Fast key repeat, in 1/60 s: repeat every 33 ms, after 417 ms
  defaults write NSGlobalDomain KeyRepeat -float 2
  defaults write NSGlobalDomain InitialKeyRepeat -float 25
  # Holding a key repeats it, no accents pop-up
  defaults write NSGlobalDomain ApplePressAndHoldEnabled -bool false

  # F1, F2...: standard function keys, media keys with Fn
  defaults write NSGlobalDomain com.apple.keyboard.fnState -bool true
  # Fn/Globe key: change input source
  defaults write com.apple.HIToolbox AppleFnUsageType -int 1
  # No emoji suggestions while typing
  defaults write com.apple.keyboard.preferences IsMixmojiSuggestionsEnabled -bool false
  # No smart quotes, dashes, double-space period, capitalization, autocorrect
  defaults write NSGlobalDomain NSAutomaticQuoteSubstitutionEnabled -bool false
  defaults write NSGlobalDomain NSAutomaticDashSubstitutionEnabled -bool false
  defaults write NSGlobalDomain NSAutomaticPeriodSubstitutionEnabled -bool false
  defaults write NSGlobalDomain NSAutomaticCapitalizationEnabled -bool false
  defaults write NSGlobalDomain NSAutomaticSpellingCorrectionEnabled -bool false
  # Tab moves through all controls in dialogs, not just text fields
  defaults write NSGlobalDomain AppleKeyboardUIMode -int 2

  # Input sources: ABC, Russian, Chinese Traditional Pinyin; emoji & symbols
  defaults write com.apple.HIToolbox AppleEnabledInputSources -array \
    '<dict><key>InputSourceKind</key><string>Keyboard Layout</string><key>KeyboardLayout ID</key><integer>252</integer><key>KeyboardLayout Name</key><string>ABC</string></dict>' \
    '<dict><key>Bundle ID</key><string>com.apple.CharacterPaletteIM</string><key>InputSourceKind</key><string>Non Keyboard Input Method</string></dict>' \
    '<dict><key>InputSourceKind</key><string>Keyboard Layout</string><key>KeyboardLayout ID</key><integer>19456</integer><key>KeyboardLayout Name</key><string>Russian</string></dict>' \
    '<dict><key>Bundle ID</key><string>com.apple.inputmethod.TCIM</string><key>InputSourceKind</key><string>Keyboard Input Method</string></dict>' \
    '<dict><key>Bundle ID</key><string>com.apple.inputmethod.TCIM</string><key>Input Mode</key><string>com.apple.inputmethod.TCIM.Pinyin</string><key>InputSourceKind</key><string>Input Mode</string></dict>'
  # Input menu in the menu bar
  defaults write com.apple.TextInputMenu visible -bool true
}

# Virtual keycodes (Carbon kVK_*, ANSI layout)
readonly KeyD=2 KeyQ=12 Key1=18 Key2=19 Slash=44 Space=49
readonly F1=122 F2=120 F3=99 F4=118 F5=96 F6=97 F7=98 F8=100 F11=103
readonly Left=123 Right=124 Down=125 Up=126
# Modifier flags. Arrow keys also carry Fn and numeric pad (0x200000) flags;
# F-keys carry Fn. Used by name in hotkey's MODS: Ctrl+Cmd+Arrow.
readonly Shift=0x20000 Ctrl=0x40000 Option=0x80000 Cmd=0x100000
readonly Fn=0x800000 Arrow=0xA00000

# Sets a shortcut from System Settings > Keyboard > Keyboard Shortcuts.
#   hotkey ID STATE MODS KEY [CHAR]
#   ID     the shortcut's number in com.apple.symbolichotkeys
#   STATE  on, off, or - to leave "enabled" unset
#   MODS   modifiers from above, joined by +: Shift+Cmd
#   KEY    a keycode from above: Space
#   CHAR   the character the key types; omitted for arrows, F-keys, Ctrl-digits
hotkey() {
  local id=$1 state=$2 mods=$(($3)) key=$(($4)) char=65535 enabled=''
  if (($# > 4)); then
    char=$(printf %d "'$5")
  fi
  case $state in
    on) enabled='<key>enabled</key><true/>' ;;
    off) enabled='<key>enabled</key><false/>' ;;
    -) ;;
    *) echo "hotkey $id: $state: not on, off or -" >&2; return 1 ;;
  esac
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" \
    "<dict>$enabled<key>value</key><dict><key>parameters</key><array><integer>$char</integer><integer>$key</integer><integer>$mods</integer></array><key>type</key><string>standard</string></dict></dict>"
}

defaults_shortcuts() {
  # Mission Control, spaces: Ctrl-Cmd-arrows, not Ctrl-arrows
  # Each action has a second ID, its Shift (slow animation) variant: off.
  hotkey 32 on Ctrl+Cmd+Arrow Up           # Mission Control
  hotkey 34 off Ctrl+Cmd+Shift+Arrow Up
  hotkey 33 on Ctrl+Cmd+Arrow Down         # Application windows
  hotkey 35 off Ctrl+Cmd+Shift+Arrow Down
  hotkey 79 on Ctrl+Cmd+Arrow Left         # Move left a space
  hotkey 80 off Ctrl+Cmd+Shift+Arrow Left
  hotkey 81 on Ctrl+Cmd+Arrow Right        # Move right a space
  hotkey 82 off Ctrl+Cmd+Shift+Arrow Right

  # Off, so apps get them
  hotkey 36 off Fn F11               # Show Desktop (F11: terminal fullscreen)
  hotkey 52 off Option+Cmd KeyD d    # Turn Dock hiding on/off
  hotkey 59 off Fn+Cmd F5            # VoiceOver
  hotkey 64 off Cmd Space ' '        # Spotlight
  hotkey 65 off Option+Cmd Space ' ' # Finder search window
  hotkey 70 off Ctrl+Cmd KeyD d      # Look up in Dictionary
  hotkey 98 off Shift+Cmd Slash /    # Show Help menu
  hotkey 118 off Ctrl Key1           # Switch to Desktop 1
  hotkey 119 off Ctrl Key2           # Switch to Desktop 2
  hotkey 190 off Fn KeyQ q           # Quick Note

  # Window > Move & Resize quarters: Ctrl-Opt-Cmd-U/I/J/K (as Rectangle)
  # sent by mac/karabiner for Win+arrow combos. ^ Ctrl, ~ Option, @ Cmd
  defaults write NSGlobalDomain NSUserKeyEquivalents -dict-add \
    "Top Left" '^~@u' "Top Right" '^~@i' "Bottom Left" '^~@j' "Bottom Right" '^~@k'
  # Edit > Emoji & Symbols: no Ctrl-Cmd-Space, so apps get it. "\0": no key
  defaults write NSGlobalDomain NSUserKeyEquivalents -dict-add \
    "Emoji & Symbols" '\0'

  # Option-Cmd-F5 (Accessibility Shortcuts): nothing in it
  fda_write com.apple.universalaccess axShortcutExposedFeatures -dict \
    feature.displayFilters -bool false feature.fullKeyboardAccess -bool false \
    feature.headMouse -bool false feature.hoverText -bool false \
    feature.hoverTyping -bool false feature.increaseContrast -bool false \
    feature.invertDisplayColor -bool false feature.liveSpeech -bool false \
    feature.mouseKeys -bool false feature.reduceTransparency -bool false \
    feature.slowKeys -bool false feature.stickyKeys -bool false \
    feature.systemTranscriptions -bool false feature.virtualKeyboard -bool false \
    feature.voiceControl -bool false feature.voiceOver -bool false feature.zoom -bool false
  # Shift five times: no Sticky Keys
  fda_write com.apple.universalaccess useStickyKeysShortcutKeys -bool false
  # Ctrl-F1..F8: off, so apps get them. ID:key; F1 keyboard access, F2..F6
  # move focus to the menu bar, Dock, window, toolbar, floating window, F7
  # change how Tab moves focus, F8 move focus to status menus.
  # "sybmolichotkey": Apple's spelling
  local focus=() pair
  for pair in 12:$F1 7:$F2 8:$F3 9:$F4 10:$F5 11:$F6 13:$F7 57:$F8; do
    focus+=("<dict><key>enabled</key><false/><key>key</key><integer>${pair#*:}</integer><key>modifier</key><integer>$((Fn+Ctrl))</integer><key>sybmolichotkey</key><integer>${pair%:*}</integer></dict>")
  done
  fda_write com.apple.universalaccess UserAssignableHotKeys -array "${focus[@]}"
}

defaults_mouse() {
  defaults write NSGlobalDomain com.apple.mouse.scaling -float 1
  defaults write NSGlobalDomain com.apple.scrollwheel.scaling -float 0.5
  defaults write NSGlobalDomain com.apple.swipescrolldirection -bool true

  # Look up & data detectors (three-finger tap): off
  defaults write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerTapGesture -int 0
  defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerTapGesture -int 0
  defaults -currentHost write NSGlobalDomain com.apple.trackpad.threeFingerTapGesture -int 0
}

defaults_menubar() {
  local it
  # Control Center modules: 2, 3 show in the menu bar; 8, 9 don't
  for it in Battery:3 Bluetooth:2 FocusModes:2 NowPlaying:2 UserSwitcher:3 WiFi:2 \
            AirDrop:8 KeyboardBrightness:9 Spotlight:8 VoiceControl:8 Weather:8; do
    defaults -currentHost write com.apple.controlcenter "${it%:*}" -int "${it#*:}"
  done
  defaults -currentHost write com.apple.controlcenter BatteryShowPercentage -bool true
  defaults -currentHost write com.apple.controlcenter BatteryShowEnergyMode -int 1
  defaults -currentHost write com.apple.controlcenter ShowSuggestions -bool false
  defaults -currentHost write com.apple.Spotlight MenuItemHidden -bool true
  # Fast User Switching: name style
  defaults write NSGlobalDomain userMenuExtraStyle -int 1

  defaults write com.apple.menuextra.clock ShowDate -int 1
  defaults write NSGlobalDomain SLSMenuBarUseBlurredAppearance -bool true
}

defaults_dock() {
  defaults write com.apple.dock tilesize -float 42
  defaults write com.apple.dock mineffect -string scale
  defaults write com.apple.dock launchanim -bool false
  defaults write com.apple.dock show-recents -bool false
  # Spaces keep their order, not by most recent use
  defaults write com.apple.dock mru-spaces -bool false
  # Switching to an app doesn't switch to a Space with its windows
  defaults write NSGlobalDomain AppleSpacesSwitchOnActivate -bool false
  # Bottom right hot corner: none (not Quick Note)
  defaults write com.apple.dock wvous-br-corner -int 1
  defaults write com.apple.dock wvous-br-modifier -int 0

  # The Dock's apps, those installed; ~/Applications first, as mac/install.sh
  local apps=(
    /System/Applications/Apps.app
    "/System/Applications/System Settings.app"
    "/System/Applications/Utilities/Activity Monitor.app"
    /Applications/Safari.app
    "/Applications/Google Chrome.app"
    /Applications/UTM.app
    "/Applications/VMware Fusion.app"
    /Applications/Ghostty.app
    /Applications/iTerm.app
  )
  local tiles=() app
  for app in "${apps[@]}"; do
    if [[ "$app" == /Applications/* && -d "$HOME$app" ]]; then
      app=$HOME$app
    fi
    if [[ -d "$app" ]]; then
      tiles+=("<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>$app</string><key>_CFURLStringType</key><integer>0</integer></dict></dict><key>tile-type</key><string>file-tile</string></dict>")
    else
      echo "Dock: no $app, skipped" >&2
    fi
  done
  if [[ ${#tiles[@]} -gt 0 ]]; then
    defaults write com.apple.dock persistent-apps -array "${tiles[@]}"
  fi
  # No folders (Downloads) on the right
  defaults write com.apple.dock persistent-others -array
}

defaults_desktop() {
  defaults write NSGlobalDomain AppleInterfaceStyle -string Dark

  # Hide desktop icons; click on the wallpaper shows the desktop only in Stage Manager
  defaults write com.apple.WindowManager HideDesktop -bool true
  defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false
  defaults write com.apple.WindowManager EnableTiledWindowMargins -bool false
  # Faster window resize animations (sheets); apps don't reopen old windows
  defaults write NSGlobalDomain NSWindowResizeTime -float 0.001
  defaults write NSGlobalDomain NSQuitAlwaysKeepsWindows -bool false
  # Restart, log out: "Reopen windows when logging back in" off
  defaults write com.apple.loginwindow TALLogoutSavesState -bool false
  defaults write com.apple.loginwindow LoginwindowLaunchesRelaunchApps -bool false

  # Screen saver after 1 hour
  defaults -currentHost write com.apple.screensaver idleTime -int 3600
}

defaults_finder() {
  # List view; group by kind; new windows: Recents
  defaults write com.apple.finder FXPreferredViewStyle -string Nlsv
  defaults write com.apple.finder FXPreferredGroupBy -string Kind
  defaults write com.apple.finder NewWindowTarget -string PfAF
  # Empty Trash items after 30 days
  defaults write com.apple.finder FXRemoveOldTrashItems -bool true
  defaults write NSGlobalDomain AppleShowAllExtensions -bool true
  defaults write com.apple.finder FXEnableExtensionChangeWarning -bool false
  defaults write com.apple.finder ShowPathbar -bool true
  defaults write com.apple.finder ShowStatusBar -bool true
  defaults write com.apple.finder _FXSortFoldersFirst -bool true
  # Search the current folder, not the whole Mac
  defaults write com.apple.finder FXDefaultSearchScope -string SCcf

  # No .DS_Store files on network and USB drives
  defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true
  defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true

  # Save and print dialogs: expanded; new documents saved to disk, not iCloud
  defaults write NSGlobalDomain NSNavPanelExpandedStateForSaveMode -bool true
  defaults write NSGlobalDomain NSNavPanelExpandedStateForSaveMode2 -bool true
  defaults write NSGlobalDomain PMPrintingExpandedStateForPrint -bool true
  defaults write NSGlobalDomain PMPrintingExpandedStateForPrint2 -bool true
  defaults write NSGlobalDomain NSDocumentSaveNewDocumentsToCloud -bool false
}

defaults_privacy() {
  # Improve Siri & Dictation, search queries sharing: off
  defaults write com.apple.assistant.support "Siri Data Sharing Opt-In Status" -int 2
  defaults write com.apple.assistant.support "Search Queries Data Sharing Status" -int 2
  # Siri: no iCloud sync; voice, language
  defaults write com.apple.assistant.backedup "Cloud Sync Enabled" -bool false
  defaults write com.apple.assistant.backedup "Enable Offline Mode For Apple Intelligence" -bool false
  defaults write com.apple.assistant.backedup "Session Language" -string en-US
  defaults write com.apple.assistant.backedup "Output Voice" -dict \
    Custom -bool true Footprint -int 2 Gender -int 2 Language -string en-US Name -string nora
  # Notifications: no summaries; previews (2)
  defaults write com.apple.ncprefs summarize_previews -bool false
  defaults write com.apple.ncprefs content_visibility -int 2
  defaults write com.apple.ncprefs play_forwarded_notifications_sounds -bool true
  # iPhone: no widgets on the Mac; Live Activities in the menu bar
  defaults write com.apple.chronod remoteWidgetsEnabled -bool false
  defaults write com.apple.controlcenter RemoteLiveActivitiesEnabled -bool true
  # AirDrop: contacts only
  defaults write com.apple.sharingd DiscoverableMode -string "Contacts Only"
  # iCloud Drive: optimize Mac storage
  defaults write com.apple.bird optimize-storage -bool true
  # Apple Advertising: no personalized ads
  defaults write com.apple.AdLib allowApplePersonalizedAdvertising -bool false
  defaults write com.apple.AdLib allowIdentifierForAdvertising -bool false
  defaults write com.apple.AdLib forceLimitAdTracking -bool true
}

defaults_apps() {
  defaults write com.apple.Safari.SandboxBroker ShowDevelopMenu -bool true

  # Activity Monitor: all processes, update every 2 s
  defaults write com.apple.ActivityMonitor ShowCategory -int 100
  defaults write com.apple.ActivityMonitor UpdatePeriod -int 2
  defaults write com.apple.ActivityMonitor ShowCategoryAppsinLast12Hours -bool true

  defaults write com.apple.iCal "first minute of day time range" -int 0
  defaults write com.apple.iCal "last minute of day time range" -int 1440

  defaults write com.apple.Music showAppleMusic -bool false
  defaults write com.apple.Music userWantsPlaybackNotifications -bool false

  defaults write com.apple.timemachine.HelperAgent DoNotAskAgainToSetUpNewDisks -bool true

  # Photos doesn't open when an iPhone or camera is plugged in
  defaults -currentHost write com.apple.ImageCapture disableHotPlug -bool true

  defaults write com.apple.dt.Xcode DVTEnableOnDeviceCodePredictions -bool false
  defaults write com.apple.dt.Xcode DVTTextEnablePredictiveCompletion -bool false
  defaults write com.apple.dt.Xcode IDEStringCatalogAutomaticCommentGenerationEnabled -bool false
  defaults write com.apple.dt.Xcode IDEAllowUnauthenticatedAgents -bool false

  defaults write com.mitchellh.ghostty SUEnableAutomaticChecks -bool false
  defaults write com.mitchellh.ghostty SUSendProfileInfo -bool false

  defaults write com.googlecode.iterm2 SUEnableAutomaticChecks -bool false
  defaults write com.googlecode.iterm2 SUSendProfileInfo -bool false

  defaults write com.lujjjh.dev.LinearMouse SUEnableAutomaticChecks -bool false
  defaults write com.lujjjh.dev.LinearMouse SUAutomaticallyUpdate -bool false
  defaults write com.lujjjh.dev.LinearMouse SUSendProfileInfo -bool false

  # VMware Fusion: no Customer Experience Improvement Program
  defaults write com.vmware.fusion collectOptionalUserData -bool false
}

main
