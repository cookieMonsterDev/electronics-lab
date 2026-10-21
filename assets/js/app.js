// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/equuleus"
import topbar from "../vendor/topbar"

// Distance (px) from the bottom within which the thread counts as "following"
// new output; scrolling further up stops auto-scroll until the user returns.
const FOLLOW_THRESHOLD = 80

const Hooks = {
  ComposerSubmit: {
    mounted() {
      this.el.addEventListener("keydown", (e) => {
        if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
          e.preventDefault()
          this.el.form.requestSubmit()
        }
      })
      // The server pushes this only once it accepted the message, so text
      // typed while a reply is still streaming is never discarded.
      this.handleEvent("composer:reset", () => {
        this.el.value = ""
        this.el.focus()
      })
    },
  },

  ChatScroll: {
    mounted() {
      this.following = true
      this.el.addEventListener("scroll", () => {
        const {scrollHeight, scrollTop, clientHeight} = this.el
        this.following = scrollHeight - scrollTop - clientHeight < FOLLOW_THRESHOLD
      }, {passive: true})

      // Stream inserts patch children without updating the container itself,
      // so `updated()` alone would miss streamed tokens.
      this.observer = new MutationObserver(() => {
        if (this.following) this.scrollToBottom()
      })
      this.observer.observe(this.el, {childList: true, subtree: true, characterData: true})

      this.handleEvent("chat:scroll-bottom", () => {
        this.following = true
        this.scrollToBottom()
      })
      this.scrollToBottom()
    },
    destroyed() {
      this.observer?.disconnect()
    },
    scrollToBottom() {
      this.el.scrollTop = this.el.scrollHeight
    },
  },
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...Hooks},
})

// Show progress bar on live navigation and form submits
// Brand primary (oklch(52% 0.15 350)); canvas colour stops need a plain hex.
topbar.config({barColors: {0: "#a23b67"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

