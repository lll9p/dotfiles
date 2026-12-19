# agy switch

def --env agys [mode: string] {
    let settings = "~/.gemini/antigravity-cli/settings.json" | path expand
    let data = if ($settings | path exists) { open $settings } else { {} }
    let orig_provider = $data.modelProvider?

    if $mode == "api" {
        $data | upsert modelProvider "gemini" | to json | save -f $settings
    } else if $mode == "account" and ("modelProvider" in $data) {
        $data | reject modelProvider | to json | save -f $settings
    }

    agy

    # restore setting.json
    let current = if ($settings | path exists) { open $settings } else { {} }
    if $orig_provider == null {
        if "modelProvider" in ($current | columns) {
            $current | reject modelProvider | to json | save -f $settings
        }
    } else {
        $current | upsert modelProvider $orig_provider | to json | save -f $settings
    }
}
