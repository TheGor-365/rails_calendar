// Entry point for the build script in your package.json
import "@hotwired/turbo-rails"
import "./controllers"
import * as bootstrap from "bootstrap"

import { installTurboConfirmation } from "./lib/wa_turbo_confirmation"
installTurboConfirmation(window.Turbo)
