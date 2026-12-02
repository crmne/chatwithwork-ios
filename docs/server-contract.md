# Server contract

What the Rails app (`crmne/chatwithwork`) adds so the iOS app feels native.
The Android app (`crmne/chatwithwork-android`) relies on the same contract;
where the two differ, this document says so. Every name here (user agent
tokens, paths, bridge component names, events, payload keys) is part of the
contract: change it on both sides at once, or version it.

Nothing here changes what a browser sees. Every difference is keyed to the
app's user agent or to what the running app says it can draw.

The iOS repository carries working references for the web half:

- `web/controllers/bridge/*.js`: the Stimulus bridge controllers, ready to
  copy into `app/javascript/controllers/bridge/`.
- `web/native.css`: the stylesheet for the apps, ready to copy into
  `app/assets/tailwind/components/native.css`.
- `Playground/server.py`: a stand-in server that behaves as this document
  says, with fixture pages written in the web app's own markup. Its pages
  are the quickest way to see what each change should produce (README,
  "Playground").

## Order of work

| Step | What | Needed for |
|---|---|---|
| 1 | [Recognize the apps](#1-recognize-the-apps), [layout](#2-the-layout-in-the-apps), [native.css](#3-the-stylesheet) | Anything to look native |
| 2 | [Authentication](#4-authentication) | Signing in and out cleanly |
| 3 | [Path configuration](#5-path-configuration) | Sheets and pull to refresh as designed, changeable without a release |
| 4 | [Bridge controllers](#6-bridge-components), then [page by page](#7-page-by-page) | Native buttons, menus, toasts, alerts, haptics, search |
| 5 | [Universal links](#8-universal-links) | Links in emails opening the app |
| 6 | [Push notifications](#9-push-notifications) | "A change is waiting for your approval" |
| 7 | [Sign-in with a provider and connecting services](#10-sign-in-with-a-provider-and-connecting-services) | Google sign-in and connector OAuth from the app |
| 8 | [The sidebar](#11-the-sidebar) | builds that list `sidebar`: no tabs, one chat screen, the native sidebar |
| 9 | [The composer](#12-the-composer) | builds that list `composer`: the app draws the composer and drives the web one |
| 10 | [Live Activities, widgets and sharing](#13-live-activities-widgets-and-sharing) | an answer followed on the Lock Screen, "Ask anything" on the home screen, and the share sheet |

Steps 1 to 4 are enough for a first TestFlight build. Until step 7 ships,
hide the "Sign in with …" buttons and the connectors' Connect buttons in the
apps (section 10 says how), because Google refuses OAuth inside a web view.

---

## 1. Recognize the apps

### The user agent

The apps put a prefix before Hotwire Native's own tokens:

```
Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)
  Chat with Work; platform=ios; version=1.2.0; build=10200; new-chat=page;
  Hotwire Native iOS; Turbo Native iOS;
  bridge-components: [alert review-prompt theme button menu search form share toast haptic context-menu auth-session notification-token]
```

(one line in reality). Android sends `platform=android` and `Hotwire Native
Android; Turbo Native Android;`. `version` is the marketing version
(`MAJOR.MINOR.PATCH`), `build` an integer. `new-chat=page;` (from the
builds that read path configuration v4, 2026-11-20) says New chat and New
bot are pages in this build, so the server draws them turning into their
chat in place as the question goes ([New chat and New
bot](#new-chat-and-new-bot-chatsnew-botsnew)); `NativeApp#new_chat_page?`
reads it. `bridge-components` lists what this build can draw; the bridge
JavaScript reads it too.

turbo-rails already provides `hotwire_native_app?` (`/(Turbo|Hotwire)
Native/`). Add what it doesn't know, as a model (`app/models/native_app.rb`):

```ruby
# The Chat with Work app on a phone, from its user agent:
#   "Chat with Work; platform=ios; version=1.2.0; build=10200; ... bridge-components: [button menu]"
class NativeApp
  PATTERN = /Chat with Work; platform=(?<platform>ios|android); version=(?<version>[0-9][0-9A-Za-z.\-]*); build=(?<build>\d+);/
  COMPONENTS = /bridge-components: \[(?<names>[^\]]*)\]/

  attr_reader :platform, :version, :build, :components

  def self.from(user_agent)
    if match = PATTERN.match(user_agent.to_s)
      components = COMPONENTS.match(user_agent.to_s)&.[](:names).to_s.split
      new(platform: match[:platform], version: match[:version], build: match[:build].to_i, components: components)
    end
  end

  def initialize(platform:, version:, build:, components:)
    @platform, @version, @build, @components = platform, Gem::Version.new(version), build, components
  end

  def ios? = platform == "ios"
  def android? = platform == "android"

  # Whether this build draws a bridge component, for markup that only makes
  # sense with it (a hidden element the component clicks).
  def supports?(component) = components.include?(component.to_s)

  def at_least?(version) = self.version >= Gem::Version.new(version)
end
```

and a concern for controllers (`app/controllers/concerns/native_app_detection.rb`,
included in `ApplicationController`):

```ruby
module NativeAppDetection
  extend ActiveSupport::Concern

  included do
    helper_method :native_app, :native_app?
  end

  private
    def native_app
      return @native_app if defined?(@native_app)
      @native_app = NativeApp.from(request.user_agent)
    end

    def native_app?
      native_app.present?
    end
end
```

`native_app?` is the switch everywhere below. `hotwire_native_app?` also
matches other Hotwire Native apps (and old Turbo Native ones); prefer
`native_app?` for anything specific to Chat with Work's apps.

Pages rendered for the apps must not be cached as browser pages: signed-in
pages already send `Cache-Control: no-store` (`prevent_response_storage`).
If a public page ever renders differently for the apps, add
`Vary: User-Agent` to it.

## 2. The layout in the apps

`app/views/layouts/application.html.erb`, when `native_app?`:

1. **Mark the document** so CSS can tell: `<html lang="en"
   <%= tag.attributes(data: { native_app: native_app.platform }) if native_app? %>>`.

2. **Viewport**: keep `<meta name="viewport" content="width=device-width,
   initial-scale=1">` (`maximum-scale=1` where the page sets it). Don't add
   `viewport-fit=cover`: without it, WebKit insets the page below the app's
   navigation bar and above its tab bar or the home indicator, keeps those
   insets in step with the bars (a large title collapsing, a search bar
   arriving), and lays `position: fixed` elements out inside them. With it,
   the page would start under the bars and have to pad itself with
   `env(safe-area-inset-*)`, which can't follow a collapsing title. At the
   bottom the app doesn't leave it to WebKit: the web view itself ends above
   the home indicator (or the keyboard), since WebKit's bottom inset came and
   went (after the keyboard went down, and on some pages from the start), and
   the composer, fixed to the page's bottom, then ran into the screen's
   rounded corners.

   Chat and new-chat screens run under the system's navigation bar like
   every other screen: its title and Liquid Glass buttons, and on iOS 26
   and later its soft scroll edge effect, which fades what scrolls up into
   the bar right under the title. WebKit's insets keep the page's top, and
   an explicit `scrollTop = 0`, below the bar, so the page draws no top
   fade and sets no room for one: the app leaves `--native-top-bar-height`
   unset, which the server reads as none. (Builds with #30's fade drew
   their own under a bar with no surface and set it to `24px`.) The composer
   still overlays the bottom.

   Two things the app does to every page: it scales its text with the
   system's text size, through `-webkit-text-size-adjust` on the root (85%
   to 140%, set at document start and again when the size changes), so
   every font size, fixed line height and rem length grows with it while
   the layout stays the screen's width (WebKit scales the root's font size,
   so rem lengths grow too, unlike Android's text zoom, and a line-height in
   rem grows twice: use unitless or px line-heights); and it sends
   `Accept-Language` in the device's language only if the app declares that
   language. The app declares English, the web app's one language today:
   when the web app adds a language, the apps add it in the same release
   (iOS: `CFBundleLocalizations` and the String Catalogs).

3. **Title**: the app shows `<title>` as the screen's title, so it must be
   the page's own short name: no environment prefix, no "Chat with Work"
   suffix. Change `document_title` (`MarketingMetadataHelper`):

   ```ruby
   def document_title
     return content_for(:title).presence || "Chat with Work" if native_app?
     safe_join([ Rails.configuration.x.environment_label, page_title ].compact, " · ")
   end
   ```

   and give every page the apps reach a `content_for :title`. A page may
   retitle itself later: a chat's `<title>` follows the chat's title as it
   changes (the automatic title arriving after the first answer, a rename
   elsewhere), and the app retitles the screen whenever `<title>` changes,
   not only when a visit renders. The page's part is a hidden copy of the
   bar's title that `Chat#broadcast_title` updates, whose
   `document-title` controller rewrites `<title>`.

   Every page's title:

   | Page | Title |
   |---|---|
   | `chats/index` | Chats |
   | `chats/show` | the chat's `display_title` |
   | `chats/new` | New chat |
   | `chats/edit` | Rename chat |
   | `chats/projects/edit` (move to project) | Move to project |
   | `projects/index` | Projects (already) |
   | `projects/show` | the project's name (already) |
   | `projects/new` / `edit` | New project / Project settings |
   | `settings/show` without `tab` | Settings (already) |
   | `settings/show` with `tab` | the tab's label: Account, People, Projects, Billing, Usage, Models, Connectors, Notifications, Sharing |
   | `accounts/index` | Organizations |
   | `devise/sessions/new` | Sign in |
   | `devise/registrations/new` | Create an account |
   | `devise/passwords/new` | Reset your password |
   | `devise/passwords/edit` | Choose a new password |
   | `users/confirmations/sent` | Check your email |
   | `shared_chats/show` | the chat's title |
   | `messages/results/show` | the tool's name, e.g. "Google Drive" |

4. **No web chrome the app replaces.** In `LayoutConfiguration`, make the
   defaults answer `false` in the apps: `show_header?`, `show_footer?` and
   `show_support_launcher?` (the floating Chatwoot launcher would sit on the
   tab bar). Keep `show_sidebar?` as it is, but render
   `application/_sidebar` differently (next point).

5. **No drawer.** The sidebar layout wraps every app page in a fixed-height
   drawer whose `.app-main` pane scrolls. In the apps the document itself
   must scroll, so the native bars can collapse their large titles and tint
   as content passes under them, and the app's pull to refresh works. In
   `application/_sidebar.html.erb`:

   ```erb
   <% if native_app? %>
     <% if Current.user && !Current.user.guest? %>
       <%= render "shared/service_reconnection_modal" %>
       <%= render "shared/usage_limit_modal" %>
       <%= turbo_stream_from Current.account, :usage_progress %>
     <% end %>
     <main class="native-main" data-controller="scroll"><%= yield %></main>
   <% else %>
     …the drawer, unchanged…
   <% end %>
   ```

   The `scroll` controller (the conversation's auto-scroll and its "latest
   message" button) then has to scroll the document: where it reads or sets
   `this.element.scrollTop`/`scrollHeight`/`clientHeight`, use
   `document.scrollingElement` when the element doesn't scroll itself
   (`getComputedStyle(this.element).overflowY` is `visible`), and its action
   becomes `scroll@window->scroll#updateScrollButtonVisibility`.

   The sidebar's contents (Recent, Pinned, the account switcher) aren't
   rendered in the apps: Chats is the app's Recent, and the switcher moves
   to Settings (section 7).

6. **Hide the environment label.** It's fixed to the top edge, which in the
   apps lies under the status bar and the navigation bar's glass. Staging
   and development builds are named "CWW Staging" and "CWW Dev" on the home
   screen, and their welcome screen shows the server's host.

7. **Confirms**: `<body … data-controller="bridge--confirm …">` (merge with
   the existing `timezone-sync`), so `data-turbo-confirm` shows a native
   alert (section 6).

8. **Flash as toasts**: `application/_flash.html.erb` renders, in the apps,
   a hidden element per message instead of the web toast:

   ```erb
   <% if native_app&.supports?(:toast) %>
     <% %i[ notice info alert error ].each do |type| %>
       <% next if flash[type].blank? %>
       <%= tag.div flash[type], hidden: true,
             data: { controller: "bridge--toast", bridge_type: type, turbo_temporary: true } %>
     <% end %>
   <% else %>
     …the web toasts, unchanged…
   <% end %>
   ```

   It stays inside the `flash-messages` frame, so flashes that arrive over
   the session's Turbo Stream (`FlashMessages#broadcast_flash_messages`)
   become toasts too. `data-turbo-temporary` keeps a toast from showing
   again when Turbo restores the page from its cache.

## 3. The stylesheet

Copy `web/native.css` to `app/assets/tailwind/components/native.css` and
import it last in `application.css`. It:

- hides, in the apps, `.native-hidden`, the drawer toggle
  (`.app-main__toggle`), the staging band (`.environment-label`), tooltips
  (`.tooltip`'s bubbles), and keyboard-shortcut hints (`.kbd-hint`, such as
  the composer's "⌘ /" or "Ctrl /"), which mean nothing on a touch screen;
- lets the document scroll, with the platform's gutter;
- keeps the conversation's composer at the bottom of what's visible: above
  the home indicator, and above the keyboard while it's up (the app resizes
  the web view, so the composer's `position: fixed; bottom: 0` lands on top
  of it);
- hides each web element a bridge component replaces, but only once
  `<html data-bridge-components>` says the running app draws it.

`.native-hidden` is the class to put on anything the native shell replaces
(page headings under a native large title, buttons that became navigation
bar buttons). Its rules are `!important` because daisyUI's component rules
sit in the later utilities layer.

## 4. Authentication

The app shows a native welcome screen when there's no session, the server's
sign-in and sign-up pages as sheets over it, and rebuilds its shell after a
sign-in. The server's part:

### 401 instead of a redirect

A request from the app without a session gets `401 Unauthorized`, not a
redirect to the sign-in page. The app then shows its welcome screen and opens
sign-in. (The app also copes with the redirect, but a 401 is cleaner: the
failed screen never shows the sign-in form in a tab.)

`lib/native_authentication_failure.rb`:

```ruby
# Devise's failure app, answering the Chat with Work apps with 401 so they
# present their own sign-in instead of following a redirect into a tab.
class NativeAuthenticationFailure < Devise::FailureApp
  def http_auth?
    super || NativeApp.from(request.user_agent).present?
  end

  def http_auth_body
    "You need to sign in."
  end
end
```

and in `config/initializers/devise.rb`:

```ruby
config.warden do |manager|
  manager.failure_app = NativeAuthenticationFailure
end
```

### Where sign-in ends

Every way of signing in (password, Google, Slack or Dropbox sign-in, a
password reset, accepting an invitation, confirming an email that signs in)
ends in `after_sign_in_path_for`. In the apps it answers with Turbo's recede
location, which the app takes as "signed in, rebuild the shell":

```ruby
# app/controllers/concerns/authentication.rb
def after_sign_in_path_for(identity)
  if native_app?
    stored_location_for(identity) || turbo_recede_historical_location_path
  else
    stored_location_for(identity) || landing_path_for(identity)
  end
end
```

`/recede_historical_location` is turbo-rails' route
(`Turbo::Native::NavigationController#recede`); nothing else to add. If a
stored location exists (an invitation link opened before signing in), the app
opens that page in its sign-in sheet; once it leads into an organization, the
app rebuilds the shell there.

The app recognizes a successful sign-in in three ways, so any of them works:
a visit to `/recede_historical_location`, a page inside an organization
(`/482139075/...`), or `/accounts`. A page that stays on `/users/...` keeps
the sheet open (wrong password, confirmation needed).

### Staying signed in

A phone app should stay signed in. In the apps:

- sign-in forms send `remember_me`, always: replace the checkbox with
  `hidden_field_tag "identity[remember_me]", "1"` when `native_app?`;
- `sign_in` calls made in code for the apps (`Invitations::AcceptancesController`,
  `Users::WorkToolAuthorizationsController`, the native sign-in redemption in
  section 10) pass `remember_me(identity)` after signing in;
- consider `config.extend_remember_period = true`, so someone who opens the
  app at least every two weeks never signs in again.

### Signing out

`after_sign_out_path_for` answers `new_identity_session_path(script_name:
nil)` in the apps. The app sees the sign-in page arrive as the redirect after
the logout form, switches to its welcome screen, and doesn't open the sign-in
sheet (it does when a session expires instead).

Before signing out, delete this device's push registration (section 9).

### Pages without web chrome

The Devise pages (`sessions/new`, `registrations/new`, `passwords/new`,
`passwords/edit`, `confirmations/new`, `confirmations/sent`) show in a native
sheet with a native title and close button. In the apps, don't render their
`.auth` page heading strip ("Sign in" eyebrow and "Welcome back") as a large
heading: mark it `.native-hidden`, or keep only the form. Keep the links
between them (forgot password, create an account): they push inside the
sheet.

## 5. Path configuration

The apps ship rules for how each URL is presented (pushed, or as a sheet; with
or without pull to refresh), and load the server's copy on every launch, which
**replaces** the bundled one entirely once it loads. Serve them as static
files:

- `public/configurations/ios_v4.json`: the rules of the sidebar builds from
  2026-11-20, where New chat and New bot are pages ([New chat and New
  bot](#new-chat-and-new-bot-chatsnew-botsnew)).
  `ChatWithWork/Resources/path-configuration.json` in the iOS repo is an
  exact copy of it (a server test reads which version `AppEnvironment` names
  and compares them).
- `public/configurations/ios_v3.json`: the sidebar builds' rules from
  2026-11-19, where New chat was a sheet like New bot, kept unchanged for
  them.
- `public/configurations/ios_v2.json`: the sidebar builds' rules before
  then, with New chat a place, kept unchanged for them (1.1.5 reads it).
- `public/configurations/ios_v1.json`: the tab builds' rules, kept for builds
  from before the sidebar, unchanged.
- `public/configurations/android_v4.json`, `android_v3.json`,
  `android_v2.json` and `android_v1.json`: the Android repo's equivalents.

Change a file to change navigation without an app release. Bump the name
only when old app builds must not read the new rules (as v2 did: a tab build
reading "replace the root" for every chat would lose its list; and v3: a
build before it starts the navigator on New chat in places, a cold start
from the New chat shortcut or a share before signing in, where a sheet
would have nothing under it; and v4: a v3 build would push New chat and
draw no hand-off for it, and only v4 builds say `new-chat=page;`); keep
serving the old name for them.

The iOS rules (v4), in order (later matches override earlier ones; patterns
are regular expressions matched against the path and query, without
anchoring unless written):

| Pattern | Context | Presentation | Pull to refresh | Notes |
|---|---|---|---|---|
| `.*` | default (push) | | on | `query_string_presentation: replace`: a visit to the page on screen with another query (a bot's tabs, a form redirecting back) replaces it rather than stacking a copy |
| `/new(\?\|$)`, `/edit(\?\|$)` | modal (`large` sheet) | | off | every new and edit form |
| `^/users/sign_in`, `^/users/sign_up`, `^/users(\?\|$)`, `^/users/password…`, `^/users/confirmation…`, `^/users/unlock…` | modal | | off | the sign-in pages |
| `/chats/\d+(\?\|#\|$)` | default | `replace_root` | on | a chat is always the one screen; nothing stacks under it |
| `/chats/new(\?\|$)`, `/bots/new(\?\|$)` | default (push) | `default` | off | `skeleton: new_chat`: New chat and New bot's sentence page are pages, pushed over the page they're opened from; what the sidebar opens is a place, the root (v3 left them the `/new` rule's sheet; v2 listed New chat with the chats above, a place) |
| `/chats/\d+\?(.*&)?from=` | default | `default` (push) | on | a chat a page opens about something on it (a bot's "Change it in a chat", its runs, Decisions' "Open chat", a side chat), pushed with back to that page |
| `^/shared/` | default | | off | |
| `/settings\?` | default | | on | a Settings tab, pushed over the Settings list (`query_string_presentation: default`, since the list and its tabs share `/settings`) |
| `^(/[0-9]+)?/home(\?\|$)`, `/decisions(\?\|$)`, `/bots(\?\|$)`, `/chats(\?\|$)`, `/projects(\?\|$)`, `/settings$` | default | `replace_root` | on | the places: home (where the app starts, below), Decisions, Bots, the chat lists, Projects, the Settings list |
| `/chats/\d+/files/` | modal (`full`) | | off | a chat's file in its viewer, over the chat ([A file](#a-file-chatsfilesshow)) |

**Where the app starts (2026-11-17, 2026-11-19).** The navigator starts on
`/<organization>/home` (`/home` before the app knows the organization,
`SidebarShell.startURL`), which redirects the sidebar builds to Decisions
(`Authentication#home_path_for`, `NativeApp#sidebar?`): Decisions' All
clear carries New chat's composer, suggestions and recipes, so a new login
still lands somewhere to type, and v3 builds, where New chat is a sheet,
have a place under it. (Before 2026-11-19 it redirected as signing in on the web does: to
Decisions once a bot or something waiting gave it something to show, else
to New chat.) It's a place, so the page it lands on is the root. Builds
before it started on `/<organization>/chats/new`, or the project's new chat
the sidebar last chose. A server older than the home (self-hosted releases
before 2026-11-17) answers its visit 404; the app then starts on the new
chat last chosen in that organization (`SidebarShell.startURLWithoutHome`),
a place in the bundled v4 rules such a server leaves in charge (v3 builds
started on the chat list, since New chat was a sheet there). A link,
shortcut, the assistant or a share that opens New chat starts the navigator
on it, the place at the root (`SidebarShell.start(at:)`, `startingPlace`),
as v2 builds did; v3 builds started on the home and brought New chat up over
it.
The home's rule is anchored at the start of the path and allows a query
(2026-11-18), so `/<organization>/home?...` is still the root, while another
page whose query only mentions the home (`?return_to=/home`) keeps its own
rule.

v1, for the tab builds, opened `/chats/new` as a sheet, pushed chats, and
treated `/chats`, `/projects` and `/settings` as tab roots.

**`skeleton` (2026-11-07).** Every rule also says which shape a new screen
draws natively until its page paints (`PageSkeleton`), merged like every
property, so the last matching rule wins:

| `skeleton` | Where | What the app draws |
|---|---|---|
| `chat` | `/chats/<n>`, its `?from=` drill-downs too | question bubbles and answer lines, and the composer at rest |
| `new_chat` | `/chats/new`, `/bots/new` | the greeting, three suggestion pills under it, and the composer at rest |
| `list` | `/decisions`, `/bots`, `/chats`, `/projects` | rows of a round mark and two lines, as many as fit |
| `settings` | `/settings` and its tabs (`/settings?tab=...`) | two sections, each a heading, a muted line and a group of rows |
| `form` | every `new` and `edit` sheet | four fields, each a label over a box |
| `page` | everything else (the `.*` rule): a bot and its tabs, a project, the panel beside a chat, Settings' own pages | a heading, two lines of text and a group of rows |
| `none` | the sign-in pages, a chat's file viewer | nothing |

The app reads it from the screen's path properties: a name it doesn't know
draws `page`, and a configuration without the property (an older server)
draws `chat` for a chat and nothing anywhere else. Every shape is drawn
the same way, in Live Wire's `--skeleton-bone` with one `--skeleton-shine`
band sweeping across every 1.4 seconds (still under Reduce Motion), with a
title bone in the bar until the page names itself, and is one VoiceOver
element, "Loading" ("Loading chat" for a chat). It goes over 200 ms once
the page has painted and Hotwire shows the web view, when the visit fails,
or after 10 seconds, and shows only when a screen first appears, never when
coming back to it. The geometry is shared with the Android app, point for
dp: a column 16 from the sides and at most 780 wide, starting 16 under the
bar, and leaving out what would pass the bottom or the composer.

Hotwire Native adds its own rules for `/recede_historical_location`,
`/resume_historical_location` and `/refresh_historical_location` after these.

## 6. Bridge components

### Installing

1. Vendor the bridge (no CDN, so visitors' IPs don't leak to one):
   `bin/importmap pin @hotwired/hotwire-native-bridge --download`
   (version 1.2.2 or later).
2. Copy `web/controllers/bridge/*.js` into
   `app/javascript/controllers/bridge/`. `pin_all_from
   "app/javascript/controllers"` and the eager loader register them as
   `bridge--button`, `bridge--menu`, and so on. Each one loads only in an app
   that lists its component in the user agent (`BridgeComponent.shouldLoad`),
   so browsers never run them.
3. Copy `web/native.css` (section 3).

### The components

Names, events and payload keys match Joe Masilotti's
[bridge-components](https://github.com/joemasilotti/bridge-components)
where a component exists there, so the Android app uses his components
unchanged. iOS draws its own versions of `button`, `menu`, `search`,
`form`, `share`, `toast` and `haptic` (so several can share the navigation
bar, and to look right on iOS) with the same messages; extra keys, which
Android ignores, are marked "iOS". Every message the bridge sends also carries
`metadata.url`.

| Component | Web → app | App → web | Stimulus controller |
|---|---|---|---|
| `button` | `left` or `right` `{title, iosImage?, androidImage?, color?, nativeAction?}`; `disconnect` | reply to `left`/`right` when tapped: click the element. Sidebar builds leave out a button whose `nativeAction` is `new-chat`: their bar has its own | `bridge--button` |
| `menu` | `connect` `{items: [{title, iosImage?, androidImage?, destructive?, checked?, nativeAction?}], color?, side?, label?, iosImage?, header?}`; `disconnect` | reply to `connect` `{index}`: click that item | `bridge--menu` |
| `search` | `connect` `{placeholder?}` | reply to `connect` `{query}` on every change | `bridge--search` |
| `form` | `connect` `{title, color?}`; `disableSubmit`; `enableSubmit`; `disconnect` | reply to `connect` when tapped: click the submit button | `bridge--form` |
| `share` | `connect` `{url?, title?, text?, color?}` (a bar button); `share` (same data, the sheet at once); `disconnect` | reply to `share` `{completed, activityType}` (iOS) | `bridge--share` |
| `toast` | `show` `{message, type?}`, type `notice` \| `info` \| `alert` \| `error` | none | `bridge--toast` |
| `haptic` | `vibrate` `{feedback}`: `success` \| `warning` \| `error`, plus (iOS) `selection` \| `light` \| `medium` \| `heavy` \| `soft` \| `rigid` | none | `bridge--haptic` |
| `alert` | `show` `{title, description?, destructive, confirm, dismiss}` | reply to `show` only when confirmed | `bridge--confirm` (Turbo confirms) |
| `theme` | `connect` `{theme: "light" \| "dark" \| null}` | none | not used yet: the web and the app both follow the system |
| `review-prompt` | `prompt` | none | not used yet |
| `context-menu` | `show` `{items: [{title, iosImage?, androidImage?, destructive?, copy?, copyHtml?, nativeAction?}], rect: {x, y, width, height}, scroll: {x, y}, title?}` | reply to `show` `{index}`: click that item (not for `copy` items) | `bridge--context-menu` |
| `auth-session` | `start` `{url, ephemeral?}`; `cancel` | reply to `start` `{url}` (the callback URL) or `{error}`: `canceled` \| `invalid_url` \| `unavailable` \| `failed` | `bridge--auth-session` |
| `notification-token` | `connect`; `get`; `offer` `{reason}` (`approval` or `answer`); `openSettings`; `key` `{key, token}` | reply to `connect`, `get` and `offer`: `{status, token?, platform, environment, appId, needsKey}` | `bridge--notification-token` |
| `sidebar` | `connect` `{}`; `changed` `{}` | reply to `connect` `{action: "perform", url, method, confirm?, destructive?}`: send a chat's action from the sidebar | `bridge--sidebar` (section 11) |
| `composer` | `connect` and `state` with the composer's state | reply to the latest `connect` `{action, ...}` | `bridge--composer` (section 12) |
| `web-composer` | `connect` and `state` `{working, waiting, run, revision, startedAt, mark, csrfToken, acceptsFiles, dictates, confirmsAttach}`, and `attached` `{id, taken, files}` | reply to the latest `connect`: `{action: "attach", id?, files}` or `{action: "dictate"}` | `bridge--web-composer` ([The web composer](#the-web-composer-2026-11-20)) |
| `file` | `connect` `{files: [{url, name, contentType?, title?}]}`; `disconnect` | none | `bridge--file` ([A file](#a-file-chatsfilesshow)) |
| `decisions` | `connect` `{waiting, here, url}`; `count` `{waiting}` | none | `bridge--decisions` ([Decisions in the bar](#decisions-in-the-bar-2026-11-20)) |

Rules for every component:

- **Once per page.** A page renders each component's controller once (one
  `bridge--button`, one `bridge--menu`, one `bridge--form`, one
  `bridge--search`...). The app keeps one native control per component and
  page, so a second element overwrites the first: the last payload wins.
  Watch for layouts that render the same partial twice (a desktop and a
  phone variant): render the controller in one of them only, or in a hidden
  holder. `toast`, `haptic` and `context-menu` send one-off events instead,
  so they may appear on as many elements as needed (every message has its
  own context menu).
- **Behavior never follows a title.** Titles are for people and will be
  translated; the apps never decide what to do from one. Where the app must
  do something itself beyond clicking the element (none yet; printing would
  be the first), the element sends a stable id, `nativeAction` (from
  `data-bridge-native-action`, for example `"print"`), and the app keys off
  that. `copy` on a context menu item is the one such action today, and it
  has a key of its own.

Details the table can't hold:

- **`button`**: one per page. The title doubles as the accessibility label
  when there's an image. Images are SF Symbol names (`iosImage`) and Material
  Symbols names (`androidImage`).
- **`menu`**: one per page; the items re-send whenever an item target
  connects or disconnects, so a Turbo Stream that turns Pin into Unpin updates
  the native menu. Put the item elements in a hidden holder
  (`<div class="native-actions" hidden>`), or reuse elements already on the
  page. A menu with `side: "left"` or a `header` is a chooser (the
  organization switcher, section 7): its button shows `label` as text, the
  current choice, and the chosen item has `checked`. Any other menu is an
  ellipsis (or `iosImage`), and `label` is its accessibility label. Android
  has no left side for actions, so it shows a chooser as a labelled action
  that opens a sheet titled with the `header`.
- **`context-menu`**: `rect` is the anchor's `getBoundingClientRect()` and
  `scroll` the window's `scrollX`/`scrollY`, both in CSS pixels; the app
  anchors its menu there. An item with `copy` text is copied by the app
  itself (with a "Copied" toast), because a page can't write the clipboard
  from a callback no tap of its own started. `copy` is the Markdown source;
  an answer's Copy item also sends `copyHtml`, the answer rendered as HTML,
  unless its reader chose "Copy answers as: Markdown" in Settings. With it,
  the app puts both on the pasteboard as one item (`public.html` and
  `public.utf8-plain-text`), so rich editors keep the formatting.
- **`alert`**: through `bridge--confirm` on `<body>`, every
  `data-turbo-confirm` becomes a native alert. The confirm text is the
  alert's title. A DELETE (or `data-bridge-destructive="true"` on the form
  or button) gets a destructive button labelled "Delete"; set the label
  with `data-bridge-confirm="Disconnect"`, add detail with
  `data-bridge-description`. A dismissed alert sends nothing, which leaves
  Turbo's submission unstarted: that's what cancelling is.
- **`notification-token`** and **`auth-session`**: sections 9 and 10.
- **`file`**: one per page, in a file's viewer. The app puts Share in the
  bar (iOS `square.and.arrow.up`, Android `share`); with one file it shares
  that file, with more (an Office file, then the PDF of its pages) its menu
  lists each by `title` first. Sharing downloads `url` with the web views'
  cookies, only from the app's own server, and hands the file itself, named
  `name`, to the share sheet (Save to Files, Print, AirDrop, other apps on
  iOS; the chooser on Android, whose overflow menu also has "Save to
  device"). The element sends `connect` again whenever it reconnects, so a
  frame that swaps it (the pages once rendered, adding the PDF) updates the
  button. native.css hides the page's own Download and the chips' Download
  once the app lists the component.

## 7. Page by page

What each page renders in the apps. "Hidden holder" means
`<div class="native-actions" hidden>`, whose elements only native components
click.

### Decisions in the bar (2026-11-20)

On every main-stack screen but Decisions, the bar's last button is
Decisions (SF Symbols' `signpost.right`, the web's Phosphor `signpost`); on
Decisions it's New chat. It sits where New chat sat, the outermost trailing
button, so a page's own buttons (a chat's panel and menu, a bot's Setup)
stand before it; sheets and forms have neither. While decisions wait, the
symbol takes the attention ink (`Palette.attentionInk`) and a small badge
at its top right says how many, on attention's own colour with dark words,
"9+" past nine, none at zero (iOS 26's bar badge; a drawn one before it).
VoiceOver reads "Decisions" or "Decisions, 3 waiting". A tap goes to
Decisions: back to it where it's the root under the screen on top (or the
home, which lands there), else as the place at the root, never a second
Decisions on the stack.

- **The page says**, through a hidden `bridge--decisions` element on every
  signed-in account page, only for builds that list `decisions`
  (`application/_native_decisions`): `connect` `{waiting, here, url}`, then
  `count` `{waiting}` whenever it changes. `waiting` is how many decisions
  wait for the person in this organization, snoozed ones left out, as the
  sidebar's Decisions row says, live on the person's `[user, :sidebar]`
  stream and loaded again as the page comes back from the background;
  `here` whether this page is Decisions; `url` Decisions, absolute. The app
  answers nothing.
- **Older servers** render no element, and the bar keeps New chat.

### Chats (`chats/index`)

- The header (`.chat-history__header`: "Chats", the count, New chat) gets
  `.native-hidden`: the app shows a large "Chats" title.
- New chat becomes a navigation bar button: the existing `link_to
  new_chat_path` gets `data: { controller: "bridge--button", bridge_title:
  "New chat", bridge_ios_image: "square.and.pencil", bridge_android_image:
  "edit_square" }` (and `.native-hidden`). Skip it when the composer is
  locked.
- Search becomes the native search bar: put `bridge--search` beside the
  existing `search` controller and mark the input as its target
  (`data-bridge--search-target="input"`); wrap the field in
  `.native-search-field`. Each query lands in the input as if typed, so
  `search#filter` runs unchanged.
- Each row's delete button only shows on hover: in the apps show it always,
  or drop it (Delete is in the chat's menu).

### A chat (`chats/show`)

- The pin button (`.app-main__actions`) goes; the chat's actions move to the
  navigation bar, in a hidden holder:

  ```erb
  <% if native_app? %>
    <div class="native-actions" hidden>
      <% if @chat.drivable_by?(Current.user) %>
        <%= link_to "New chat", new_chat_path(project_id: @chat.project&.number),
              data: { controller: "bridge--button", bridge_ios_image: "square.and.pencil",
                      bridge_android_image: "edit_square" } %>
      <% end %>
      <div data-controller="bridge--menu" data-bridge-label="Chat options">
        <%= render "pins/menu_item", pinnable: @chat %>                    <%# data-bridge--menu-target="item", bridge-title Pin/Unpin, ios-image pin/pin.slash %>
        <% unless @chat.in_project? %>…Share link (opens the share dialog)…<% end %>
        <% if own chat %>…Rename (edit_chat_path), Move to project (edit_chat_project_path), Delete (chat_path(@chat, recede: 1), turbo_method delete, turbo_confirm, bridge-destructive)…<% end %>
      </div>
    </div>
  <% end %>
  ```

  Each item needs `data-bridge--menu-target="item"`, a `data-bridge-title`,
  and `data-bridge-ios-image`/`-android-image`: Pin `pin`/`keep`, Unpin
  `pin.slash`/`keep_off`, Share link `link`/`link`, Rename `pencil`/`edit`,
  Move to project `folder`/`drive_file_move`, Delete `trash`/`delete` with
  `data-bridge-destructive="true"`. The pin item must keep the id that
  `pins/update.turbo_stream.erb` replaces, so the menu updates in place.
- **Message actions** (`messages/_assistant`, `messages/_user`): add
  `bridge--context-menu` to the message's own controllers
  (`data-controller="markdown clipboard bridge--context-menu"` on
  `.message--assistant`, `"clipboard bridge--context-menu"` on
  `.message--user`). It goes on the message, not on `.message__actions`,
  because the hidden copy source it reads sits beside the actions, and a
  Stimulus target has to be inside its controller's element. Then mark the
  copy source (`_assistant`'s `<pre data-clipboard-target="source">`,
  `_user`'s `<div data-clipboard-target="source">`) as
  `data-bridge--context-menu-target="copySource"`, mark each action in
  `.message__actions` `data-bridge--context-menu-target="item"` with a short
  `data-bridge-title` and symbols (Copy `doc.on.doc`/`content_copy` with
  `data-bridge-copy="true"`, Retry `arrow.clockwise`/`refresh`, Branch into a
  new chat `arrow.triangle.branch`/`call_split`, Share link `link`/`link`),
  and add one more button at the end of `.message__actions`, shown only in
  apps that draw the menu:

  ```erb
  <button type="button" class="message__action message__more" aria-label="More actions"
          data-bridge--context-menu-target="trigger" data-action="bridge--context-menu#show">
    <%= icon_tag "dots-three" %>
  </button>
  ```

  native.css hides the other icons and shows this one once the app says it
  draws `context-menu`.
- **Rating and reporting an answer (2026-10-27).** The answer's thumbs
  (`messages/feedbacks/_buttons`) are items of its menu too, after Copy:
  Good answer (`hand.thumbsup`/`thumb_up`) and Bad answer
  (`hand.thumbsdown`/`thumb_down`), each a `button_to` the app clicks like
  Retry; once pressed, its title is "Remove your rating" and its symbols the
  `.fill` ones. A thumb opens the reasons under the answer, in the page, and
  Bad answer's include "Offensive or harmful": that's the in-app report
  Google Play's AI-Generated Content policy and the App Store's guideline 1.2
  ask for. Nothing changes in the app: the menu shows whatever items come.
- **Retry** asks through the retry dialog today. In the apps, render the
  retry action as the dialog's own `button_to` with
  `form: { data: { turbo_confirm: "Retry this answer?", bridge_confirm: "Retry",
  bridge_description: "Everything after the question, including this reply,
  will be removed, and the assistant will answer it again." } }` instead of
  the button that opens the dialog: the native alert asks.
- **Approvals** (`messages/tool_calls/_approval`): add haptics to the two
  forms: the approval form `data: { controller: "bridge--haptic",
  bridge_feedback: "success", action: "turbo:submit-start->bridge--haptic#vibrate" }`,
  the denial form the same with `bridge_feedback: "warning"`. The input request
  form (`_input_request`) gets `success` on Send.
- **Composer** (`chats/_form`): add `bridge--haptic` with
  `data-bridge-feedback="light"` to `#new_message`, and
  `turbo:submit-start->bridge--haptic#vibrate` to the form's actions.
  The composer itself stays the web's (the rainbow edge is the brand); the
  app keeps it above the keyboard and above the home indicator. Its
  keyboard-shortcut hint (`.kbd-hint`, "⌘ /" or "Ctrl /") stays in the
  markup: native.css hides it in the apps, where it means nothing.
- **Share link dialog** (`chats/share_links/_dialog`): next to Copy link, a
  Share button for the public link, so it can go to Messages or Mail:
  `data: { controller: "bridge--share", action: "bridge--share#share",
  bridge_url: shared_chat_url(token), bridge_title: @chat.display_title }`,
  rendered only when `native_app&.supports?(:share)`.

### Beside a chat (`chats/panels/show`, server 2026-11-05)

The web's side panel (agents, side chats, the chat's details) as a page of
its own, `/chats/<n>/beside`, since the chat screen has no room beside it.

- The `.*` rule pushes it over the chat with back to it, a drill-down. It
  shows the panel's tabs (Details, Agents once the chat has some, Side
  chats), all drawn on the page and switched in place, never as a visit
  (server 2026-11-07: a visit per tab was a new screen each, and lagged);
  each tab keeps its `?tab=` address through `replaceState`, and the page
  restores the tab chosen last when Back brings it again. It's kept live
  by the chat's broadcasts and never shown to guests. The `composer` shows
  on Side chats only: the bridge sends `visible: false` on the other tabs.
- Its rows open their chats with `?from=chat`, so the `from=` rule pushes
  them over it with back to it. New side chat is a form that goes to the
  new side chat.
- In sidebar builds the app draws New chat itself, so the chat's bar
  `button` opens this page. Bar buttons carry no badge, so the symbol is
  the count of agents and side chats: `N.circle` to 50, `.fill` while one
  works or waits for an approval, `sidebar.right` at none, titled "Side
  chats and more, N" for VoiceOver. The server replaces that button over
  the chat's stream as the count changes. Where the bar's one button is
  something else (a bot's Setup or Make bot, a try's) and in the tab
  builds, "Side chats and more" is the chat menu's first item instead.
- Nothing in the app changes for it.

### Decisions (`decisions/index`)

A place, replacing the root. Deciding never leaves it: approvals answer with
Turbo Streams, and a form that leaves the board's frame redirects back to
the page's own address, which the board keeps in Turbo's history, so the
page refreshes in place instead of stacking a copy. A decision's "Open chat"
links to `/chats/<n>?from=decisions`, which the `from=` rule pushes over
Decisions with back to it; any other link to a chat replaces the root.

### New chat and New bot (`chats/new`, `bots/new`)

Pages, not sheets (v4, 2026-11-20; Carmine: "On the phones, we should switch
from sheets to pages for sure"), so the web's turn into the chat in place
works here as on the web: Send, and the question is on screen at once. The
app's composer sits at the foot of either page.

- **Where they open.** What the sidebar opens is a place, the root, like
  every row there (`Places`): its New chat and New bot (the sidebar page's
  or the native one's) start at once while the drawer slides shut, and
  New chat's keyboard comes once it has shut (`SidebarShell.open(url:)`,
  `whenDrawerShut`; builds before 2026-11-20 started the visit only then).
  So does New chat from a shortcut, Siri, a widget, a share
  (`chatwithwork://new-chat`) or a link (`SidebarShell.openNewChat`), and a
  cold start from one starts the navigator on it. Opened from a page (the
  bar's New chat over a chat or any place, Bots' New bot, a project's or a
  bot's New chat, Decisions), the configuration's `default` pushes it with
  Back to that page (`SidebarShell.startNewChat`), in place since
  2026-11-20 (below). A New chat already on top
  takes the keyboard (and a share's words and files) rather than another
  stacking on it (`ComposerController.onNewChat`). Notifications open their
  chat as before.
- **Opened from a page, in place (2026-11-20).** New chat and New bot's
  sentence page opened from a page (the bar's New chat on Decisions, Bots'
  New bot, a link) come up where that page stands, with no slide and no
  skeleton: the visit is pushed without animation, so Back still returns
  to that page, and the new screen shows the page it was opened from until
  its own has drawn (`NewChatHandOff.opensInPlace`, the same picture the
  turn into the chat uses). The sidebar's, a shortcut's and a share's New
  chat stay places at the root.
- **The keyboard, where the page's composer shows (2026-11-20).** WebKit
  brings the keyboard up only for a focus that follows a touch in the page,
  and New chat opened by the person loads its page after the tap. So the
  app takes the keyboard at once with a field of its own, out of sight
  (`KeyboardHandOff`), and, once New chat's composer connects
  (`web-composer`), focuses its editable and hands the keyboard to the web
  view, with anything typed meanwhile. A page that never asks for it lets
  the keyboard go after 10 s. After Send the keyboard goes down as the page
  turns into its chat, and stays down; in a chat it stays up.
- **Turning into the chat (`NewChatHandOff`).** The app's composer sends
  through the page's hidden form (`composer` `send`), and the server draws
  the question, Thinking and the chat's dock in place in the same request;
  the hidden web composer reports `working: true`, so the app's shows Stop,
  and the page's `<title>`, so the bar, says "New chat". The server's
  redirect to `/chats/<n>` arrives as a visit proposed with the form's
  response (`VisitProposal.options.response`). When that visit goes to a
  chat without `from=`, the main stack has nothing over it, and the screen
  on top shows New chat, New bot, the home or Decisions and started that
  form (`formSubmissionDidStart`, checked against the session's screen on
  top), the app routes it again with Hotwire's `replace` presentation and no
  animation: the chat takes that screen's place in the stack, so a page
  pushed over a chat stays pushed over it with its Back, and a root stays
  the root; never the root under a pushed page. The new screen gets no
  skeleton, and the page and composer the old one showed stay up over it
  until the response has rendered (Hotwire hides the moved web view until
  then) and the chat's composer has connected, then cross-fade onto the
  same picture in 0.15 s; no second request, no spinner. Back from the chat
  goes where New chat was opened from, never to an empty New chat. On a
  server older than v4 the same replace happens; the page simply shows
  until the chat's page renders.
- **Refused.** A refusal, an error or no connection puts the page back as
  it was, and the web composer's `text` gives the app's field the words
  back (`ComposerController.takeBackRefused`, for a send from such a page).
- **The title** follows the page's `<title>`: "New chat" or "New bot", "New
  chat" while it sends, then the chat's title.
- **The keyboard.** New chat opened by the person (a tap on New chat, a
  link, a shortcut) takes the keyboard (`ComposerController.focusesOnConnect`);
  a page that arrives by itself (a redirect, a cold start on the home)
  doesn't.
- **The draft.** Leaving a New chat without sending (Back, another place)
  keeps what was typed in the app, per organization, until the next New chat
  opens with it, or Send or signing out clears it (`NewChatDraft`): the web
  keeps no draft for a chat that doesn't exist yet.

v3 builds bring both up as sheets that close onto the chat; v2 builds made
New chat the shell's root, whose screen the chat replaced; tab builds open
it as a sheet and push the chat. `MessagesController#create`'s HTML fallback
(`redirect_to @chat`) must stay a 303 for Turbo.

### Projects (`projects/index`, `projects/show`)

- `projects/index`: the heading's kicker and `<h1>` get `.native-hidden`
  (the app shows a large "Projects" title), and the lede under them stays;
  New project becomes a `bridge--button` (`plus`/`add`), its
  `.page__actions` hidden.
- `projects/show`: keep the header's summary and description; New chat here
  becomes the `bridge--button` (`square.and.pencil`/`edit_square`); Pin,
  Settings, Leave and Archive go into a `bridge--menu` in a hidden holder.

### Settings (`settings/show`)

The web's settings is a side navigation beside the open tab. In the apps:

- `/settings` without `tab` renders the list of sections, one `.rows__row`
  link per `settings_nav_link` (icon, label, `caret-right`), like iOS
  Settings. Below them, a Log out row (`button_to
  destroy_identity_session_path(script_name: nil), method: :delete, form: {
  data: { turbo_confirm: "Log out of Chat with Work?", bridge_confirm: "Log out" } }`).
- `/settings?tab=…` renders only that tab, without `.settings__nav` and
  `.settings__header` (the app titles it).
- The organization switcher (`application/_account_switcher`) moves to the
  top of `/settings` as a `bridge--menu` on the left of the navigation bar,
  when the person is in more than one organization:

  ```erb
  <div class="native-actions" hidden>
    <div data-controller="bridge--menu" data-bridge-side="left" data-bridge-label="<%= Current.account.name %>"
         data-bridge-header="Organizations">
      <% accounts.each do |account| %>
        <%= link_to account.name, chats_path(script_name: account.slug),
              data: { bridge__menu_target: "item", bridge_checked: account == Current.account } %>
      <% end %>
      <%= link_to "New organization", new_account_path(script_name: nil), data: { bridge__menu_target: "item", bridge_ios_image: "plus" } %>
    </div>
  </div>
  ```

  Link to `chats_path` rather than `new_chat_path`: the app rebuilds its shell
  inside the organization a link leads into. A tab build lands on the chat
  list; a sidebar build on that organization's new chat (the sidebar's own
  switcher links to `new_chat_path` directly).
- Forms that save (Account, notification preferences, MCP servers) keep their
  web buttons; the ones in sheets (new and edit pages) use `bridge--form`.

### Forms in sheets (every `new` and `edit`)

- The submit button moves to the navigation bar: `data-controller="bridge--form"`
  and `data-action="turbo:submit-start->bridge--form#submitStart
  turbo:submit-end->bridge--form#submitEnd"` on the form,
  `data-bridge--form-target="submit"` and a short `data-bridge-title`
  ("Create", "Save", "Move") on the submit.
- On success, in the apps, answer with `recede_or_redirect_to` (turbo-rails)
  and a notice: the app closes the sheet and shows the notice as a toast. A
  create that should land on the new record (a project) keeps redirecting to
  it: the app closes the sheet and pushes the record.
- On failure, render with `:unprocessable_entity` as now: the sheet stays.

Turbo asks for a Turbo Stream first on every form it submits, so actions
that answer both formats (`ChatsController#update`, `#destroy`) would send
the app their stream. The native-only markup says what it wants instead: the
forms in sheets and the items in a page's native menu carry `recede=1` (a
hidden field, or a query parameter on `data-turbo-method` links), and the
action goes back first:

```ruby
# app/controllers/concerns/native_app_detection.rb
def recede_in_app?
  native_app? && params[:recede].present?
end
```

```ruby
# ChatsController
def update
  if @chat.update(chat_params)
    return recede_or_redirect_to(@chat, notice: "Chat renamed.") if recede_in_app?
    …as now…
end

def destroy
  @chat.deactivate
  return recede_or_redirect_to(chats_path, notice: "Chat deleted.") if recede_in_app?
  …as now…
end
```

### Deleting

The chat's Delete menu item (`chat_path(@chat, recede: 1)` with
`data-turbo-method="delete"`) pops the chat in tab builds and shows "Chat
deleted." as a toast. Sidebar builds have nothing under their one chat
screen, so the server answers them with Decisions, their home, which
replaces the root (2026-11-19; before, a new chat in the deleted chat's
list), and the notice as a toast: nothing of the deleted chat, its title
included, stays. Should a recede still reach the root (an older server),
the app opens the home itself (`SidebarShell.openHome`). Deleting another chat (from the chat list, or the sidebar's long
press while a different chat shows) keeps its Turbo Stream and leaves the
screen as it is. The same for other destroys reached from their own page
(`ProjectsController#destroy` from a project's menu).

### A file (`chats/files/show`)

A chat's file chips (`messages/files/_chip`) and an answer's links to files
it made open the file's viewer, `/:account/chats/:number/files/:signed_id`
(the server's `docs/file-store.md`, "Previews"): a PDF's or an Office file's
pages as pictures rendered on the server (LibreOffice and poppler in a
sandbox, with the file's own fonts), a CSV as a table, Markdown and text as
an answer shows them, pictures, and HTML in a frame where nothing runs. So a
deck the assistant made shows as its slides without PowerPoint on the phone.

- The path configuration presents it full screen over the chat (`modal`,
  `full` on iOS; `hotwire://fragment/web/modal` on Android), titled with the
  file's name from `<title>`, with the app's close button. The page's own
  title and close are `native-hidden`, and its bar, then holding only
  Download, goes too once the app lists `file`.
- Share is the `file` component's: `connect` `{files}` with the file, then
  the PDF of its pages once they're rendered. Each `title` says what the
  file is, as its chip does (`"PowerPoint"`, `"PDF"`), and the apps add the
  verb: with two files, iOS's Share menu and Android's Share and Save
  dialogs list them by it. A build without the component gets the page's
  own Download, which opens as files always did (below).
- While the pages render, the page asks for its frame
  (`file_preview_pages`) again every second or so; nothing native.
- The page allows zooming (no `maximum-scale`); Android turns on its web
  view's pinch zoom for these pages only.

### What the network costs, and loading ahead (2026-11-20)

The pages load Decisions, New chat and New bot ahead once idle
(`helpers/preload.js`), only on a network that costs nothing. WKWebView
tells a page nothing about the network, so the app keeps
`window.chatWithWorkNetwork = { metered, constrained }` current in every
web view it shows pages in (`NetworkCost`, one `NWPathMonitor` started at
launch): `metered` is `isExpensive` (cellular, a personal hotspot),
`constrained` is `isConstrained` (Low Data Mode). A user script at document
start sets it for each page that loads (the latest one added wins, as for
the text size), and every change sets it on the pages already open and,
when the network costs nothing, calls `window.chatWithWork?.preload?.()`.
Until iOS first reports a path, pages hear nothing and don't load ahead.
Nothing goes to the server.

As the drawer starts to open (its button or the edge swipe), the app calls
`window.chatWithWork?.preload?.()` in the main web view, never the sidebar
page's, so what the drawer opens is ready by the time it's tapped.

The sidebar's places, New chat and New bot's sentence page included, start
their visit at once while the drawer slides shut; only New chat's keyboard
waits for it to be shut, and a form (a modal: Rename, Move to a project)
waits for it too, so no picture of the screen under the sheet shows the
drawer.

### Pull to refresh and coming back (2026-11-18)

Pulling a page down at its top calls the page's `window.chatWithWork.refresh()`
(`PullToRefresh`, in place of Hotwire Native's action on the visitable view's
refresh control), awaited with `callAsyncJavaScript`: a chat's frame comes up
to date in place, what's typed, the focus and the scroll kept, and any other
page refreshes by morphing. The control spins until the promise settles. A
page without `chatWithWork` (an older server) gets Hotwire Native's refresh,
a cold reload of the whole page, which is what every refreshable page did
before. The chats' rules turn `pull_to_refresh_enabled` on once this is
released, in the bundled configuration and the server's `ios_v2.json`
together; a chat loads all its messages, so nothing at its top competes with
the pull.

Coming back from the background needs nothing from the app: WKWebView fires
`visibilitychange` as the app returns, and the page reopens its connection
and brings a chat up to date in place itself (the server's docs/ui/chat.md,
"Coming back").

### Links the app handles itself

Nothing to do, but worth knowing:

- Links to another site open in an in-app browser. Links to files
  (`/rails/active_storage/...`, like a viewer's Download in a build without
  `file`) are downloaded with the person's session and open in Quick Look,
  which shows PDFs, images and Office documents with Share, Save to Files
  and Print. A chat's files themselves open in their viewer (above).
- In tab builds, a link to another tab's list (`/482139075/projects` from a
  chat) switches tabs instead of pushing a copy of the list. Sidebar builds
  replace the root with it, as with every place.
- A link into another organization rebuilds the shell there.
- `recede_or_redirect_to(url, notice:)`, `refresh_…` and `resume_…` show the
  notice (or `alert`) on their URL as a toast (`AppShell.notice(in:)`): the
  page beneath isn't loaded again, so its own flash would never show.

### Offline chats (2026-11-04)

The pages' service worker keeps the chats someone opens readable offline
(the Rails app's `docs/offline-chats.md`). WKWebView runs a service worker
only for app-bound domains, so the app lists them in `WKAppBoundDomains`
(`chatwithwork.com` and `staging.chatwithwork.com` in every build, and Debug's
`chatwithwork.localhost` and the playground's `localhost`;
`CWW_APP_BOUND_*_DOMAIN` in `Config/`) and its web views set
`limitsNavigationsToAppBoundDomains` whenever the server they load is one of
them (`AppBoundDomains`). What that means for the pages:

- The main frame loads only the server's own pages. Nothing else needs it:
  links to other sites leave through the router (an in-app browser, or the
  system for `mailto:` and other schemes), a Turbo visit redirected to
  another site goes the same way, provider sign-ins and connections through
  `bridge--auth-session`, and purchases aren't offered in the app. A plain
  form (`data-turbo="false"`) whose answer redirects to another site would
  fail: hand it to the system browser as the provider sign-ins are.
- Frames of other sites still load (MCP Apps on `chatwithwork-apps.com`),
  and so do assets from the CDN. The support widget isn't shown in the
  apps (`show_support_launcher?`).
- The bridge's scripts run on the bound domains only, which is where its
  pages are. A build pointed at a server outside the list (a computer on the
  network) doesn't limit its web views and runs no worker; list its host in
  `Config/Local.xcconfig` (`CWW_APP_BOUND_LOCAL_DOMAIN`) or the bridge
  doesn't load there either.
- The web views' data (`Library/WebKit`, where the encrypted copies live) is
  kept out of backups.
- Launched with no connection, the root visit (a new chat, or the last chat
  within ten minutes) gets what the worker answers: the kept copy, or
  `/offline.html`. The sidebar shows the last JSON each organization sent
  (`SidebarCache`: Application Support, unreadable while the phone is
  locked, out of backups, deleted on signing out), so a chat opened before
  opens from it as usual and the worker serves its copy.

## 8. Universal links

Links to chatwithwork.com in emails and messages should open the app.

Serve `GET /.well-known/apple-app-site-association` over HTTPS with
`Content-Type: application/json`, no redirect, and no authentication (Apple's
CDN fetches it). A controller outside any account (`disallow_account_scope`,
`skip_forgery_protection`), building the JSON from configuration so the team
ID stays out of the public app repository:

```json
{
  "applinks": {
    "details": [
      {
        "appIDs": ["TEAMID.com.chatwithwork.app"],
        "components": [
          { "/": "/native/*", "exclude": true },
          { "/": "/users/auth/*", "exclude": true },
          { "/": "/*callback*", "exclude": true },
          { "/": "/oauth/*", "exclude": true },
          { "/": "/mcp/*", "exclude": true },
          { "/": "/rails/*", "exclude": true },
          { "/": "/admin*", "exclude": true },
          { "/": "/support/*", "exclude": true },
          { "/": "/chats*" },
          { "/": "/projects*" },
          { "/": "/settings*" },
          { "/": "/accounts*" },
          { "/": "/device*" },
          { "/": "/invitations/*" },
          { "/": "/shared/*" },
          { "/": "/users/password/edit*" },
          { "/": "/users/confirmation*" },
          { "/": "/*/chats*" },
          { "/": "/*/projects*" },
          { "/": "/*/settings*" },
          { "/": "/*/join/*" },
          { "/": "/*/device*" }
        ]
      }
    ]
  },
  "webcredentials": {
    "apps": ["TEAMID.com.chatwithwork.app"]
  }
}
```

- `TEAMID` is the Apple Developer team ID (`Rails.application.credentials.dig(:apple, :team_id)`).
- Staging serves the staging and development builds instead:
  `TEAMID.com.chatwithwork.app.staging` and `TEAMID.com.chatwithwork.app.debug`.
- Everything not listed (the marketing site, OAuth callbacks, the native
  handoff URLs) keeps opening in the browser. The callbacks matter most: an
  OAuth flow running in Safari must come back to Safari.
- `webcredentials` lets iOS offer the person's saved chatwithwork.com
  passwords in the sign-in sheet.

The Android app's `/.well-known/assetlinks.json` is in the Android repo's
contract.

## 9. Push notifications

The first notification: **"A change is waiting for your approval"**, when a
reply parks at a tool call waiting for its driver. Then "A question is
waiting for your answer" for MCP elicitation.

### Asking

The app offers notifications once per install, at the moment they help, never
right after signing in. The layout's hidden `notification-token` element
(with `data-bridge--notification-token-offers-value="true"`) sends `offer`
the first time a chat page shows a change or question waiting for the person
(`.thinking--approval`, reason `approval`), or an answer still working after
15 seconds (reason `answer`). The app then shows a short native explanation,
"Want a nudge when it's ready?", worded for the reason:

- `approval`: "Chat with Work can tell you when a change waits for your
  approval, so you can leave the app while it works."
- `answer`: "Chat with Work can tell you when an answer is ready, so you can
  leave the app while it works."

with Not now and Continue, then iOS's own prompt if the person continues. It
replies to `offer` as to `get`. An offer the app doesn't make (it offered
before, or iOS has its answer) replies at once with the current state. iOS
asks only once anyway; afterwards Settings › Notifications is the way to turn
them on. Android does the same on Android 13 and later, where
`POST_NOTIFICATIONS` is a runtime permission; earlier versions have nothing
to ask. (Builds before `offer` asked once after the first sign-in.)

### Registering a device

The app never talks to the server on its own. A page asks it for a token
through `notification-token` and posts it with the person's session and CSRF
token (`web/controllers/bridge/notification_token_controller.js`). When the
person allows notifications anywhere but the page itself (an offer, or
another page's Turn on), the app answers the latest `connect` of
every `notification-token` on screen again with the new state, so the page
registers the token without waiting for the next page (the bridge keeps a
message's callback, so a second reply reaches it):

- In Settings › Notifications, a "Push notifications" row in the apps, with
  `data-controller="bridge--notification-token"` and
  `data-bridge--notification-token-url-value="<%= native_push_registrations_path %>"`,
  and a Turn on button (`bridge--notification-token#enable`, which shows
  iOS's permission prompt the first time) and an Open Settings button
  (`#openSettings`, for someone who turned them off). native.css shows the
  right one from `data-push-status`.
- In the app layout, a hidden element with the same controller and no
  buttons, so a token that changed reaches the server (at most once a day per
  token, tracked in `localStorage`).

`POST /native/push_registrations` (JSON, signed in, CSRF-protected, outside
any account):

```json
{ "push_registration": { "token": "a1b2…", "platform": "ios", "environment": "sandbox", "app_id": "com.chatwithwork.app.debug" } }
```

- `token`: hex for APNs, the FCM registration token for Android.
- `environment`: `sandbox` or `production` (which APNs gateway); Android
  sends `production`.
- `app_id`: the bundle identifier (iOS), which is the APNs topic, or the
  package name (Android).

Answer `201` with `{ "id": …, "notification_key": "…" }`. Upsert by
`(platform, token)`: a token moves to whoever registers it last (someone else
signed in on that phone). Remember it in the session
(`session[:native_push_token] = token`).

**The notification key (2026-10-26).** `notification_key` is the phone's key
for fetching what its notifications say (below, "The words"): the same for as
long as the token stays its person's, so pages registering at once all get the
same one; signing out deletes it with the registration, and someone else
registering the token gets another. The page hands it to the app with
`notification-token`'s `key` `{key, token}`, and the app keeps it with the
token it belongs to, in a keychain group the app shares with its notification
service extension (`CWW_KEYCHAIN_GROUP`, readable after the phone's first
unlock, never in a backup). Until the app holds a key for the current token,
its replies say `needsKey: true`, and the page registers at once instead of
once a day. Signing out forgets it.

The model, outside any account (one phone gets every organization's
notifications for its person):

```ruby
# bin/rails generate model PushRegistration identity:references platform:string token:string environment:string app_id:string app_version:string last_registered_at:datetime
# add_index :push_registrations, [ :platform, :token ], unique: true
class PushRegistration < ApplicationRecord
  belongs_to :identity
  enum :platform, { ios: "ios", android: "android" }, validate: true
  validates :token, :environment, :app_id, presence: true
end
```

`Users::SessionsController#destroy`, before `super`: delete the registration
whose token is `session[:native_push_token]`, so the next person on that
phone doesn't get the last one's notifications.

### Sending

APNs over HTTP/2 with token authentication (a `.p8` key): the `apnotic` gem
is the usual client. Credentials: `apple.team_id`, `apple.push_key_id`,
`apple.push_key` (the `.p8` contents). Topic: the registration's `app_id`.
Gateway: `api.sandbox.push.apple.com` for `sandbox`, `api.push.apple.com`
for `production`. Android: Firebase Cloud Messaging HTTP v1 (the Android
contract).

A job per notification (`PushDeliveryJob`, shallow: find the
`PushRegistration`, call `deliver_now(payload)`). APNs answers `410
Unregistered` or `400 BadDeviceToken` for a token that's gone: destroy the
registration.

### The payload

Notifications go through Apple's and Google's servers, so they carry **no
content**: never a chat title, a question, an answer, a tool's arguments or a
file name. The organization's name and the service's name are fine.

```json
{
  "aps": {
    "alert": { "title": "Acme", "body": "A change is waiting for your approval in Slack." },
    "sound": "default",
    "thread-id": "chat-482139075-42",
    "category": "approval_waiting",
    "mutable-content": 1
  },
  "path": "/482139075/chats/42",
  "kind": "approval_waiting",
  "notification_id": "Zm9vYmFy--YmF6--cXV4"
}
```

- `path` (required): the page to open, on this server, starting with `/`.
  The app opens it inside the right organization (a chat as the root of the
  sidebar shell, other pages over it).
- `thread-id` groups a chat's notifications.
- `category` is the kind; the app registers one category per kind, each with
  what the notification says when the person hides previews in iOS's
  settings ("Your answer is ready."), never the chat's words.
- `kind`: `approval_waiting` or `input_requested` (body: "A question is
  waiting for your answer in Notion."), `answered`, `failed`, `handed_off`,
  `decisions_waiting`.
- `notification_id` and `mutable-content` (2026-10-26): an id the app can't
  read, for fetching the notification's words, sent only to someone whose
  "Show the chat and its answer" is on, except failures always carry a
  reference so the extension can check that they still apply.

### The words (2026-10-26)

A notification shows the chat's title and the start of the answer, or, for a
change or question, what waits and what's to decide, like the web's browser
notifications, without those words passing through Apple: the app's
notification service extension (`NotificationService/`, the target
`ChatWithWorkNotifications`) fetches them from the server as the push
arrives, before iOS shows it:

```
GET /native/notifications/<notification_id>
Authorization: Bearer <the phone's notification key>
Accept: application/json

200 {"title": "Acme launch", "subtitle": "Waiting for your approval in Slack", "body": "Post the launch recap to #acme-launch"}
```

`subtitle` comes only for what waits ("Waiting for your approval in Slack",
"Waiting for your answer in Notion", "3 decisions are waiting for you").
`body` is at most 180 characters of plain text. The server answers only the
notification's recipient's phone, while they can still read the chat, and
gives their phone only what happened (the push's own words) once they turn
"Show the chat and its answer" off; anything else (no key, a key that isn't
theirs, an id that's wrong or more than a day old) is `401` or `404`. There's
no session or cookie, `Cache-Control: no-store`, and the id stays out of the
server's request logs. The extension waits at most 8 seconds, and shows the
push as it came when there's no key, the server answers anything but `200`,
or nothing comes in time. iOS hides title, subtitle and body when the person
turns previews off.

An authorized old failure that has resolved answers `200` with
`{suppressed: true, title, body}`. The words are content-free: the
organization and "This notification is no longer current. Open the chat
for its latest status." The extension uses them quietly, removes the
sound and failed hidden-preview category, and sets passive interruption.
Complete suppression requires Apple's restricted notification filtering
entitlement, which this app does not have. Android drops these responses;
older clients show the neutral fallback words. A failed network request
or denied reference still follows the normal fallback above.

**Decisions digest (server, 2026-10-26).** Once 3 or more decisions wait for
someone, a new one's push becomes `decisions_waiting` instead of
`approval_waiting` or `input_requested`, at most every 30 minutes: title the
organization, body "4 decisions are waiting for you.", `path` the
organization's `/decisions`, `thread` `decisions-<account>`. The server keeps
sending Android each wait's own push until this app says it knows
`decisions_waiting`; iOS gets the digest now, and opens its `path` like any
other.

### When

In `Chat::ToolApprovals`, where a reply parks at calls waiting for a person
(`show_waiting_tool_calls`), queue one notification to the driver's identity
per chat and waiting call, unless that person has a push registration and
answered in the last minute (they're looking at it). Same for
`Chat::ToolInputs`. Add a toggle to Settings › Notifications ("Approvals and
questions on your phone") before adding any other kind.

## 10. Sign-in with a provider and connecting services

Google refuses OAuth inside an embedded web view
(`disallowed_useragent`), passkeys don't work there, and a provider's session
in Safari can't be reused. So both flows run in the system's secure browser
sheet (`ASWebAuthenticationSession` on iOS, an Auth Tab on Android), whose
cookies are Safari's, not the app's. The server hands the flow over to that
sheet with a one-time URL, and the sheet hands the result back by redirecting
to the app's callback scheme, `chatwithwork://`.

**iPhone and iPad (2026-10-27).** The server offers `platform=ios` no
provider sign-in at all, on the sign-in and sign-up pages alike: the App
Store asks an app that signs in with another company's account to offer
Sign in with Apple beside it (guideline 4.8). Email and a password, or a
passkey, sign in; the sign-in page tells someone who signed up with a
service to choose a password first. Android keeps them. Connecting services
(below) is unchanged on both.

**Sidebar builds** (section 11) get these flows from the ones Chat with
Work Desktop uses (`Native::SignInsController`, `Native::HandoffsController`,
`DesktopHandBack`), which also accept the apps' callbacks
`chatwithwork://sign-in` and `chatwithwork://handoff`. The page hands any form
that leaves for a vendor's sign-in to `auth-session` `start` with a
`/native/handoffs/<token>` URL, and provider sign-in forms with a
`/native/sign_ins/new?...&callback=chatwithwork://sign-in` URL, both
**non-ephemeral**, so the sheet uses Safari's own chatwithwork.com session:
the person signs in there once, and each later connection is one tap. The
callback URLs below are unchanged. The rest of this section is the original
design, kept for the record.

**In tab builds**, hide in the apps the "Sign in with Google / Slack /
Dropbox" buttons (`devise/sessions/new`, `devise/registrations/new`) and each
connector's Connect and Reconnect buttons (`shared/_connector`,
`shared/_connect_choice`, the connect dialog), replacing them with "Connect
services from chatwithwork.com on a computer". Disconnecting, pausing and
changing access work in the app as they are.

### Signing in with a provider (signed out)

1. On the sign-in and sign-up pages, in the apps, each provider form gets:

   ```erb
   data: { controller: "bridge--auth-session", action: "submit->bridge--auth-session#signIn",
           bridge__auth_session_url_value: new_native_sign_in_path(provider: "google_oauth2") }
   ```

   (`provider`: `google_oauth2`, `slack` or `dropbox`). The controller makes
   a PKCE pair, keeps the verifier, and asks the app to open
   `/native/sign_ins/new?provider=google_oauth2&challenge=…` in the sheet.

2. `GET /native/sign_ins/new` (in the sheet, so in Safari's session):
   validate `provider` against the three, store
   `session[:native_sign_in] = { "provider" => …, "challenge" => …, "started_at" => … }`,
   and render a page that posts to the provider's existing sign-in action
   (`/users/auth/google_oauth2`, `/slack_authorization` or
   `/dropbox_authorization`) with this session's CSRF token: a form submitted
   by script, with a visible Continue button for no-script.

3. The provider's flow runs as on the web and ends in a sign-in
   (`sign_in_and_redirect` in `OmniauthCallbacksController`, `sign_in` in
   `WorkToolAuthorizationsController`) and a redirect. One `after_action`
   in `ApplicationController` turns that redirect into the hand-back:

   ```ruby
   after_action :hand_sign_in_back_to_app, if: -> { session[:native_sign_in].present? && redirecting_within_site? }

   # A redirect to the provider is the flow still on its way; one back into
   # our own pages is where it ends.
   def redirecting_within_site?
     return false unless response.redirect?
     host = URI(response.location).host
     host.nil? || host == request.host
   end

   def hand_sign_in_back_to_app
     pending = session.delete(:native_sign_in)
     if current_identity
       token = NativeSignIn.issue(identity: current_identity, challenge: pending["challenge"])
       sign_out(:identity)                  # Safari keeps no session of ours
       response.location = "chatwithwork://sign-in?token=#{token}"
     else
       response.location = "chatwithwork://sign-in?" + { error: "failed", message: flash[:alert].to_s }.to_query
     end
   end
   ```

   (Redirects to `chatwithwork://` need `allow_other_host`; setting
   `response.location` directly sidesteps the check, so keep the target
   fixed as here.)

4. The sheet closes on the `chatwithwork://` redirect; the app hands the URL
   back to the page. The controller posts `token` and `verifier` (and the
   page's CSRF token) to `POST /native/sign_ins` in the web view, as a full
   page submission.

5. `POST /native/sign_ins`: find the `NativeSignIn` by the token's digest,
   check it's unexpired (two minutes) and unused, and that
   `Base64.urlsafe_encode64(Digest::SHA256.digest(params[:verifier]), padding: false)`
   equals its `challenge`; mark it used; `sign_in` and `remember_me` its
   identity; `redirect_to after_sign_in_path_for(identity)` (the recede, so
   the app rebuilds). On any failure, `redirect_to new_identity_session_path,
   alert: "That sign-in didn't finish. Try again."`.

   ```ruby
   # bin/rails generate model NativeSignIn identity:references token_digest:string:uniq challenge:string expires_at:datetime used_at:datetime
   class NativeSignIn < ApplicationRecord
     belongs_to :identity

     def self.issue(identity:, challenge:)
       token = SecureRandom.base58(32)
       create!(identity:, challenge:, token_digest: Digest::SHA256.hexdigest(token), expires_at: 2.minutes.from_now)
       token
     end
   end
   ```

   The verifier never leaves the web view, so a token that leaks (a link
   another app intercepted) can't be redeemed anywhere else.

### Connecting a service (signed in)

1. In the apps, each connector's Connect form (and Reconnect, and Add another
   account) gets `data: { controller: "bridge--auth-session", action:
   "submit->bridge--auth-session#handoff" }`. On submit the controller posts
   the form's action path and fields to `POST /native/handoffs`:

   ```json
   { "handoff": { "path": "/482139075/google_workspace_authorization", "params": { "access": "change" }, "return_to": "/482139075/settings?tab=connectors" } }
   ```

2. `POST /native/handoffs` (signed in, CSRF-protected): check `path` is one
   of the connector authorization actions (the `*_authorization` routes, the
   hosted MCP route, `/users/auth/google_oauth2` with a connector param),
   create a `NativeHandoff` (identity, user, path, params, `return_to`
   checked with `safe_return_path`, a token digest, five minutes, single use)
   and answer `{ "url": native_handoff_url(token) }`.

3. The controller asks the app to open that URL in the sheet.
   `GET /native/handoffs/:token`: mark the handoff used, sign its identity in
   for this browser session only (no remember), set
   `session[:native_handoff] = handoff.id`, and render the same kind of
   auto-submitting page as above, posting `params` to `path` with this
   session's CSRF token.

4. The connector's flow runs as on the web and ends in a redirect back into
   the app's pages (Settings › Connectors with a notice, or with an alert on
   failure). A second `after_action` hands it back:

   ```ruby
   after_action :hand_connection_back_to_app, if: -> { session[:native_handoff].present? && redirecting_within_site? }

   def hand_connection_back_to_app
     handoff = NativeHandoff.find_by(id: session.delete(:native_handoff))
     status = flash[:alert].present? ? "failed" : "connected"
     sign_out(:identity)
     response.location = "chatwithwork://handoff?" + { status:, message: (flash[:alert] || flash[:notice]).to_s, return_to: handoff&.return_to }.compact.to_query
   end
   ```

5. The sheet closes; the controller visits `return_to` with
   `Turbo.visit(…, { action: "replace" })`, and the page shows the new
   connection. A canceled sheet changes nothing.

### The callback URLs

| URL | Meaning |
|---|---|
| `chatwithwork://sign-in?token=T` | signed in with a provider; redeem T with the verifier |
| `chatwithwork://sign-in?error=failed&message=M` | the provider's sign-in failed; M is the alert |
| `chatwithwork://handoff?status=connected&message=M&return_to=P` | the service is connected |
| `chatwithwork://handoff?status=failed&message=M&return_to=P` | it isn't; M says why |

The scheme is `CWW_CALLBACK_SCHEME` in the iOS build settings; the same on
Android.

## 11. The sidebar

### The sidebar page (2026-11-17)

Where the server names one, the drawer shows the server's own sidebar: the
web sidebar's column alone, as a page, kept loaded in a web view of its own
beside the navigator (`SidebarWebController`). What it shows changes with the
server, never with an app release; the native sidebar below stays as the
fallback for servers that name none.

- **Which page.** Every signed-in page's hidden `bridge--sidebar` element
  sends `connect` `{page, belongsTo}`: `page` is the organization's sidebar
  page (`/<organization>/sidebar`, `SidebarsController`), `belongsTo` the path
  the page on screen belongs under (its `data-sidebar-belongs-to`, so a bot's
  chat raises its bot's row) or null. An older server sends `{}`. The first
  `page` loads; a different one (another organization's) loads in its place;
  a connect without one unloads it and the native sidebar shows. The app
  remembers the page per organization (`SessionMemory.sidebarPagePath`) and
  loads it at launch, before the first page connects. Only pages in the main
  stack count, not a sheet's.
- **The web view.** The default website data store, so it shares the
  navigator's cookies, kept to the app-bound domains like the navigator's, laid
  out inside the safe area on the sidebar's sunken canvas, transparent until
  it paints, with no zoom, no bounce and no scrolling of its own (the page's
  list scrolls inside it). Its user agent is WebKit's with the app's tokens
  (`Chat with Work; platform=ios; version=…; build=…;`) and nothing after
  them: no `Hotwire Native`, `Turbo Native` or `bridge-components`, so the
  server draws it for the app (`data-native-app`) while none of the page's
  bridge controllers load where nothing would answer them, and the page never
  keeps it as the app's user agent (`app_user_agent`). It's shown once the
  page says `ready`; until then the native sidebar shows.
- **Page to app**, JSON objects through `window.webkit.messageHandlers.sidebar`
  (the main frame, from this server only):
  - `{event: "ready"}`: drawn and listening. The app shows it and answers
    with `current`.
  - `{event: "visit", url}`: a row, New chat, Decisions, Settings, a form's
    redirect, anything Turbo would visit. The app closes the drawer and opens
    `url` as a place (Places), as a native row does; another organization's
    page switches organization and the sign-in form signs out, as any
    proposal does. A link off this server (the person's menu's Help, a
    `target=_blank` link) comes as a visit with an absolute URL: a web page
    opens in Safari's sheet over the app (`SFSafariViewController`), never in
    the drawer or the navigator, and `mailto:` and `tel:` links open in their
    apps.
  - `{event: "close"}`: the header's close button.
  - `{event: "confirm", id, title, description, confirm, dismiss,
    destructive}`: Turbo's `data-turbo-confirm`, worded as `bridge--confirm`
    words it. The app asks in its own alert and answers with `answer`.
- **App to page**, on `window.chatWithWorkSidebar`:
  - `current(url, belongsTo)`: the page on the main stack's top screen, after
    each `connect` from it and on `ready`. The page marks its row.
  - `refresh()`: back in the foreground, where the page's streams may have
    missed something; the page reloads itself while online.
  - `answer(id, confirmed)`.
  - `closed()` (2026-11-20): the drawer closed, however it closed (the edge
    swipe back, a tap beside it, the close button, a visit). The page ends
    row picking and closes its menus, so nothing is left open the next time
    the drawer opens. The app calls it as `closed?.()`, so a page without it
    is left alone.
- **Navigation.** Only the page itself may load in the web view. Any other
  main-frame navigation (a link Turbo doesn't follow, `target=_blank`, a
  redirect) is cancelled and goes where a `visit` would; the sign-in form,
  reached by the page's own load or a 401, means the session is gone and the
  navigator reloads, which signs out as any page does, while one the person
  reached from the menu's Sign out signs out straight away. Requests that
  answer in place (pins, sections, the filter, Delete in a row's menu) stay
  in the page, which keeps itself live on the person's streams: the app
  fetches no JSON, polls nothing and ignores `changed` while it shows the
  page. Deleting the chat on screen from its row sends a `visit` to Decisions
  (New chat before 2026-11-19).
- **A stale token.** The page stays loaded for hours, so its CSRF token can
  go stale (the person signed in again, the session rotated), and then its
  in-place requests answer 422. The app adds a script of its own to the page
  (`SidebarPage.staleScript`): when a Turbo request answers 422 it posts
  `{event: "stale"}` to the app, which loads the page again, with a fresh
  token, while it stays on screen. The page needs to do nothing for it; a
  request made outside Turbo (a plain `fetch`) isn't seen, and a server
  whose own validation answers 422 in place would reload the page too.
- **Failing.** A 404 (a server without the page), another error, or no
  network before the page ever showed hands the drawer back to the native
  sidebar, and the next `connect` tries again; a page that showed stays as it
  was drawn. Offline, the page's service worker serves its last copy where it
  runs (the app-bound domains), else the native sidebar shows its cached JSON.
- **Retiring the JSON.** The server keeps `/native/sidebar` and `changed` for
  builds before this one. Once the stores' builds in use all know the page,
  it drops them; this app keeps the native sidebar only for self-hosted
  servers older than the page, and drops it once those have updated.

### The native sidebar


**Same head in both views (2026-11-01).** The native sidebar draws what the
web's does at a phone's width, and both views open the same way, so switching
moves nothing: Decisions, the Chats | Bots switch, the head (the list selector
and a square plus), and the search, all fixed above what scrolls. The server
and the apps change together; builds from before ignore the new keys, and a
build from now on keeps working on a server without them.

- `list` and each of `lists` gain `url`, the project's page (null otherwise),
  which the selector's menu offers as "Open <project>".
- `links.chats` is the list's page, the list's last row once `next` is null
  and it holds a chat ("See all, by date", or "Open <project>"), never while
  searching.
- `bots` gains `list` (what the web's Bots view shows, the app's default) and
  `lists` (the same choices as the Chats view's: My bots, All bots, the
  projects), each of `lists` also with `pinned`, `current`, `url`, and
  `new_url`, New bot in that list; `bots.new_url` is the chosen list's.
- `BOT` gains `description`, what it does, null if nothing says, and `lists`,
  the keys of the lists holding it. All bots always come at once, so the app
  narrows them itself, with no fetch, and remembers the key per organization,
  as it does the Chats view's, apart from the web's choice. Bots search every
  word in the name and `description`, never the state.
- New chat and New bot are one quiet card as the web's (`.sidebar__new`): 36
  points, as tall as the selector, on its surface with its hairline, never
  solid, holding what it makes with a small + disc of ink on its corner (the
  Chats half's `bubble.left.and.bubble.right` for New chat, the web's
  `chats-circle`, and the bot mark for New bot, holding still; 2026-11-06), its
  edge stronger while its page is on screen, opening `links.new_chat` or the
  chosen list's `new_url`. The bar's New chat keeps `square.and.pencil`, the
  platform's compose button. There are no New chat, New bot or Instructions rows;
  `links.instructions` stays for older builds, and Instructions stays in
  Settings.
- The selector's menu: My and All (My noting "only you"), "Projects you're
  on", then "Open <project>", All projects… and New project, with a check on
  the chosen one. In Bots the name is followed by how many wait in the list.
- Pinned follows the search, chats list with no `group` headings, as on the
  web, and a bot's row ends as the web's does: `waiting` with a dot, Failed,
  Paused, or `next_run`, or nothing.
- Each chat has `builds_bot` (2026-11-06), that it's a chat making a bot: its
  row wears the bot mark before its title, or in a pin's icon's place, and says
  "Makes a bot" to VoiceOver. A server without the key means false. Tries with
  such a chat, or a bot made from one, aren't in `chats` or `sections` (the
  server's `Chat.listed`), so the app does nothing for them; a pin stays until
  its person takes it off, as on the web.
- With no `bots.lists` (an older server) the Bots view keeps its card in the
  selector's place, opening the Bots page.

**Bots' colours and faces (2026-11-04).** Each `BOT` also carries its mark
and the web row's second line: `colour`, the paper of its mark (`#RRGGBB`,
`Bot::Colours`), `face` (`thinking`, `writing`, `waiting`, `happy`, `flat`,
or null for the blink; `BotsHelper#bot_face`), `line` (what waits for the
person, that it failed, works now or is paused, else what its latest run did,
else when it first runs), `line_tone` (`attention`, `negative`, `live`, or
null), and `line_when` ("now", "12 min", "08:00", "Fri", or null). The app
draws each bot as the web's `bots/_sidebar_bot`: its mark as a sticker as
tall as both lines, the whole bubble in `colour` under black lines and eyes
in both themes, with `face` in place of the blink (thinking and writing
moving in two steps, still under Reduce Motion) and the live dot while it
works; beside it the name (a shared bot's project icon) with `line_when` at
its end in mono, and under it `line` in its tone's ink, ending in `waiting`
as a count in attention's wash. Without `line` (an older server) the row
stays one line ending in its state.

**Instructions and order (2026-10-29, replaced above).** Optional
`links.instructions` opens the same notes as the chosen web chat list,
including its project when applicable. Older servers can omit the link.

Builds that register the `sidebar` bridge component (so the user agent's
`bridge-components` lists it) drop the tab bar. `native_app.supports?(:sidebar)`
is the server's switch for anything that differs.

### The shape

- **One root screen.** One navigator whose root is the place on screen: the
  app opens on the organization's home, Decisions ("Where the app starts",
  section 5), or, launched again within ten minutes of leaving a chat that
  is still answering or waiting, on that chat. `/chats/<number>` replaces
  the root, so switching chats never stacks screens and the web view, shared
  by every screen, never reloads the app; New chat and New bot are pages,
  pushed over the page they're opened from (path configuration v4; v3 made
  them sheets, v2 made New chat a place). Everything the sidebar opens is a
  place, never a step (Carmine, 2026-11-05): a chat, Decisions, Bots, a bot,
  Projects, a project, Settings, Instructions, and New chat and New bot. A place replaces the root (`replace_root` in the path
  configuration, and `Places` for what the configuration pushes elsewhere,
  like a bot from Bots), so places never stack and there's no back to an
  earlier one. Only drill-downs are pushed over a place, with back to it (a
  bot from Bots, a Settings tab from the Settings list); every form is a
  sheet. Deciding on Decisions never navigates: the board keeps its address
  in Turbo's history, so a form that redirects back to it refreshes it in
  place.
- **The bar.** The sidebar button on the leading side of the root, the place
  on screen, in place of back (`sidebar.left`); what you drill down to from
  it gets back. New chat on the trailing side of every main
  screen (`square.and.pencil`), and the page's own `button`, `menu`, `form` and
  `share` beside them. A page's `button` with `nativeAction: "new-chat"` is
  left out.
- **The sidebar** slides in from the left and pushes the chat aside, opened by
  the bar's button or a swipe from the screen's left edge (on the root screen
  with nothing over it), closed by a tap or a swipe on the chat, or by picking
  something. Top to bottom: Decisions (below), the Chats | Bots switch (below), the list selector (`list`; its menu lists `lists`,
  then All projects… and New project) with New chat as a square plus beside it,
  the search field (titles, natively; the first search loads `all=1`),
  from a server with neither `waiting.url` nor `links.decisions` the Decisions row (the list of
  `waiting.items`; earlier builds called it "Waiting for you"), from a server
  without `bots.items` the Bots row instead of the switch (`links.bots`, with
  `bots`' count, dot, or next run), Pinned (`pins`), then the person's
  own sections (`sections`, below),
  then the chats (under one "Other chats" heading when there are sections,
  as on the web) with a live dot while `state` is `processing` and an attention dot while
  `waiting`, the next page loading from `next` near the end. At the foot,
  the person and the organization; its menu lists `organizations` (each
  opening its `url`), All organizations, New organization, and Settings.

### The JSON

`GET /:account/native/sidebar` (`Native::SidebarsController`), with
`Accept: application/json`, the web view's cookies and the app's user agent:
no token of its own. `list=<key>` picks the list (the app remembers the
choice per organization), `all=1` returns every chat in it, and `next` is the
path of the following page. A signed-out request gets `401`.

```json
{
  "organization": {"id": "482139075", "name": "Northwind Studio", "initials": "NS"},
  "organizations": [{"id": "482139075", "name": "Northwind Studio", "initials": "NS", "current": true, "role": "admin", "url": "/482139075/chats/new"}],
  "person": {"name": "Maya Hart", "email": "maya@northwind.example", "initials": "MH", "avatar_url": null},
  "list": {"key": "recent", "name": "My chats", "kind": "recent", "hq": false},
  "lists": [{"key": "recent", "name": "My chats", "kind": "recent", "hq": false, "pinned": false, "current": true}],
  "links": {"new_chat": "/482139075/chats/new", "bots": "/482139075/bots", "settings": "/482139075/settings",
            "projects": "/482139075/projects", "new_project": "/482139075/projects/new",
            "organizations": "/accounts", "new_organization": "/accounts/new"},
  "waiting": {"count": 2, "url": "/482139075/decisions", "items": [
    {"key": "tool_call-311", "title": "Launch date in #launch", "url": "/482139075/decisions?decision=tool_call-311",
     "kind": "approval", "decision": "approval", "summary": "Post the launch date in #launch", "chat_url": "/482139075/chats/42",
     "project": "Website relaunch", "since": "2026-10-25T08:14:00Z",
     "family": "permission", "label": "Permission",
     "asker": {"kind": "chat", "name": "Launch date in #launch", "project": "Website relaunch"}},
    {"key": "tool_call-318", "title": "Refund for order 1182", "url": "/482139075/decisions?decision=tool_call-318",
     "kind": "bot", "decision": "approval", "summary": "Refund order 1182 in full", "chat_url": "/482139075/chats/57",
     "project": "Website relaunch", "since": "2026-10-25T09:02:00Z",
     "family": "permission", "label": "Permission · runs a command",
     "asker": {"kind": "bot", "name": "Front desk", "project": "Website relaunch"}}]},
  "bots": {"count": 1, "attention": true, "next_run": null,
           "url": "/482139075/bots", "new_url": "/482139075/bots/new", "items": [BOT]},
  "pins": [CHAT],
  "sections": [SECTION],
  "chats": [CHAT],
  "next": "/482139075/native/sidebar?list=recent&before=41&asked=2026-10-24T09:00:00.000000Z"
}
```

where `CHAT` is `{"number": 42, "title": "…", "url": "/482139075/chats/42",
"state": "idle", "waiting": false, "project": "Website relaunch" or null,
"asked_at": "2026-10-25T08:12:00Z", "group": "Today", "actions": [ACTION]}`. A list's `kind` is
`recent`, `all` or `project`; a waiting item's `approval`, `question` or
`bot`; a chat's `state` `idle`, `processing` or `error`. Links that don't
apply are `null` (a guest's `new_chat`, `bots`, `projects` and
`new_project`), and so is `bots` for a guest. Every URL is a path on this
server.

**Decisions at the sidebar's top (2026-10-28).** As the web's sidebar does
(`decisions/_sidebar_button`), the app draws Decisions as a button of its
own at the top of the sidebar, just before the Chats | Bots switch, or at
the top where there's no switch (guests, older servers)
(`sidebar.decisions`). It's outlined like the list switcher, since it's the
one thing there that asks for the person: the signpost the web's
Decisions wears (Phosphor `signpost`; SF Symbols' `signpost.right`, also on
the Decisions shortcut and quick action; `checklist` before 2026-11-20),
"Decisions" spelled out, and at its end `waiting.count` as a
small badge on the attention wash, its outline taking the attention edge,
or the happy bot and a quiet "All clear" at 0. VoiceOver reads "Decisions" and "N waiting" or
"None waiting". It opens `waiting.url` (or `links.decisions`). The same
data as before, no new keys. A server with neither `waiting.url` nor
`links.decisions` keeps the Decisions row lower in the sidebar instead. Builds from 2026-10-27 to
2026-10-28 drew it as a pill in the root screen's bar beside the sidebar
button (`shell.decisions`); that pill is gone, and returning to the
foreground or a `changed` refetches the JSON only while the sidebar is open
again (launch still fetches it once when deciding whether to reopen a
recent chat).

**Decisions (server, 2026-10-26).** `waiting` now lists decisions, not chats:
everything waiting for the person across their chats, agents, bots' runs
and the bots they handle (the server's `Decision`, `docs/decisions.md`).
`waiting.count` is what waits now, `waiting.snoozed` how many they put off,
and `waiting.url` the web Decisions page (`/:account/decisions`), also in
`links.decisions`. Each of the first 50 `items` keeps `title` (its chat's),
`kind` and `project` as before, and its `url` now opens the Decisions page
on it (`/:account/decisions?decision=<key>`), one decision at a time with its
card, "Why you" and the context below it; `chat_url` is its chat. New keys:
`key`, `decision` (`approval`, `question` (a server's), `ask` (the
assistant's own question with options, `ask_decision`), `draft`, `editor`,
`handoff`), `summary` (one line saying what's to decide) and `since`.
Opening `waiting.url` or an item's `url` in the web view is all a first
version needs: the page decides through the chat's own cards, swiping left
or right on it moves between decisions, and the sidebar's `changed` follows
its count.

**Who asks (server, 2026-10-27).** Each of `waiting.items` also carries
`asker`, `{"kind": "bot", "name": "Front desk", "project": "Website
relaunch"}` (`kind` `bot`, `agent` or `chat`, `project` null outside one),
the server's `Decision#asker`. The list of `waiting.items` (shown only from a
server without `waiting.url`, in the sidebar's Decisions row) leads each row with `asker.name`, then
`summary` and the project under it, as the web's decision row does. Without
`asker` the row is as before.

**Question or Permission (server, 2026-11-04).** Each of `waiting.items`
also carries `family`, `question` or `permission` (the server's
`Decision#family`), and `label`, the web tag's words for it ("Question",
"Permission · runs a command", "Permission · deletes", `DecisionsHelper#decision_kind_label`).
The row draws `label` on a line of its own under the summary, small, in the
monospaced face and the faint ink, as the web's decision row and queue show
their tag (`sidebar.waiting.tag`); without `label` it spells the family
("Question", "Permission"), and without either the row is as before. Like the
rest of the row, it shows only from a server without `waiting.url`: with one,
Decisions opens the web page, which draws the tag itself. Never branch on
`label`'s words, which may be translated: `family` is the stable key.

**Chats | Bots (server, 2026-10-27).** `bots` also carries `url` (the Bots
page), `new_url` (New bot) and `items`, the person's bots and the shared ones
they read, as the web sidebar's Bots view lists them (`bots/_sidebar_list`),
those that need them first. `BOT` is `{"id": 5, "name": "Front desk", "url":
"/482139075/bots/5", "group": "needs_you", "project": "Website relaunch",
"state": "waiting", "state_label": "Waiting for you", "tone": "attention",
"waiting": 1, "working": false, "next_run": null}`: `group` is `needs_you` or
`quiet`, already in order; `project` a shared bot's, null for a personal one;
`state` one of `waiting`, `failed`, `working`, `paused`, `next`, `listening`
and `idle` (`Bot::Overview#state`), with the web's words in `state_label`
and its `tone` (`attention`, `negative`, `live`, `positive`, or null);
`waiting` how many decisions wait for the person in it; `working` whether one
of its chats is answering now; `next_run` its next timed run, if any.

With `items`, the sidebar draws a segmented Chats | Bots switch just under
Decisions, above the list switcher, in place of the Bots row
(`sidebar.switch.chats`, `sidebar.switch.bots`): two equal halves, each its
icon and label centred together, the Bots half's dot hanging past its label. Its Bots half shows an attention dot, never a number,
while `bots.attention`: Decisions carries the one count. Chats shows the
sidebar as before. Bots keeps the same skeleton: the same head and search
(first paragraph of this section), then the bots, under "Needs you" and
"Quiet" only when both have some. Each row is the bot mark (with a live dot
while `working`), the name, a shared bot's folder icon, and its state at the
end. A tap opens `url` like any sidebar link. With no bots at all it says
"Your bots, and the ones shared with you, show up here." and offers a primary
New bot; a list that's only empty says "No bots here yet." The app
remembers the chosen half per install. Guests get no `bots`, so no switch;
a server that sends no `items` keeps the Bots row. The sidebar keeps checking
every five seconds while open and a bot is `working`, as it does for a chat.

**The chosen half, tapped again (2026-11-07).** A tap on the half of the
switch that's already chosen opens its page, as the web's switch does: Chats
the chats page on the chosen list (`/:account/chats?list=<list.key>`), Bots
the Bots page on the list the Bots view shows (`bots.url`, else `links.bots`,
with `?list=<key>`, this install's choice, else the server's). Both pages
take `list=`, since the app keeps its own choices, and both are places, so
they replace the root. A tap on the other half only switches, as before.

**Long press (2026-10-26).** Each `CHAT` carries `actions`, what the web
row's menu offers for it, in its order: `rename`, `pin` or `unpin`,
`section`, `project` and `delete`, the creator's own only where the web's
are (someone else's project chat offers Pin and Move to section). `ACTION`
is `{"key": "delete", "title": "Delete", "method": "delete", "url":
"/482139075/chats/42", "iosImage": "trash", "androidImage": "delete",
"confirm": "Delete this chat?", "destructive": true}`; `confirm` and
`destructive` only where they apply. A long press on a chat's row opens
them as a native menu (titles and symbols as sent, `destructive` in red).
Picking one with `method` `get` opens its `url` like any link (Rename and
the Move pages are sheets); any other goes to the page on screen as a reply
to its `sidebar` component's latest `connect`, `{action: "perform", url,
method, confirm, destructive}`, and the page sends it as the web's link
would: a Turbo request with that method, behind the native alert where
there's a `confirm`. Its answer lands on that page: deleting the chat on
screen replaces it with a new chat (section 7, "Deleting"), anything else
leaves the screen as it is, and the sidebar follows through `changed`.
Without `actions` (an older server) a long press does nothing.

**Sections (2026-10-26).** `sections` are the person's own sidebar
sections (the server's `ChatSection`, its `docs/ui/chat.md`, "Sections"),
in their order, the same in every list: `SECTION` is `{"id": 7, "name":
"Customers", "collapsed": false, "chats": [CHAT], "edit_url":
"/482139075/sidebar/sections/7/edit", "collapse_url":
"/482139075/sidebar/sections/7/collapse", "position_url":
"/482139075/sidebar/sections/7/position"}`, its `chats` this list's chats
in it, newest question first, all of them (not paged). The list's `chats`
(and `all=1`'s) are then only those in no section. The app draws each
section after Pinned as a heading (a caret, its name and how many chats it
holds) with its chats below it unless `collapsed`, then the list's chats
under "Other chats". A tap on a heading opens or closes it at once and
sends `collapse_url` to the page on screen like a chat's action (`post`
closes it, `delete` opens it), so every device shows it the same; a long
press offers Rename (`edit_url`, a sheet). The search covers the sections'
chats too. Without `sections` (an older server) the list is as before.

### Keeping it current

The app fetches the JSON when the sidebar opens (if anything changed since),
every five seconds while the sidebar is open and one of its chats is
working, and when the list goes stale while it's open. Two things mark it
stale: returning to the foreground, and a page saying so: every signed-in
page in these builds carries one hidden
`<div data-controller="bridge--sidebar">`, subscribed to the person's own
sidebar streams, which sends `changed` (debounced) when a stream message for
the web's sidebar arrives. Either refetches at once if the sidebar is open;
a closed sidebar refetches when it next opens.

## 12. The composer

**Off for now (2026-11-20).** Carmine: the next builds ship New chat and New
bot as pages with the web composer showing. The app leaves `composer` out
of its user agent's `bridge-components` (`BridgeRegistry.drawsComposer`, one
constant, so turning it back on is one line), so the server keeps the web
composer in sight (native.css hides it only under
`html[data-bridge-components~=composer]`) and sets no
`--native-composer-height`. The web view stops at the keyboard
(`KeyboardAvoidance.install`), so the docked web composer rides on it, and
WebKit's bar over the keyboard (arrows and Done) is left out
(`FormAccessory`). Suggestions fill the web composer as on the web. While
it's off, what follows from the native composer is off too: the Live
Activity started from `working`, share-sheet files (shared words still
arrive through `/chats/new?text=`), the kept New chat draft, the app's
dictation and its glow and haptics; the skeletons draw the composer where
the web one sits (under New chat's greeting, at a chat's foot). The
`web-composer` component below brings back the Live Activity, shared files
and a widget's Dictate; the web composer has its own glow, dictation
(recorded in the page, `WebUIController` granting the microphone) and
haptic on send (`bridge--haptic`, `light`). WebKit shows the keyboard only
for a focus that follows a tap in the page, so a page focusing its composer
by itself gets the caret but no keyboard. The rest of this section, up to
the web composer, describes the composer when it's on.

### The web composer (2026-11-20)

Builds that don't draw the composer register `web-composer` instead of
`composer`, never both, so the page knows which one it talks to. The web
composer (`#new_message`) carries `bridge--web-composer`
(`web/controllers/bridge/web_composer_controller.js`) beside
`bridge--composer`, each loading only where the app lists its component.
The page draws and sends everything; the app only needs to know when an
answer runs, and has a way to hand the composer what came from outside the
page.

- **Web to app**: `connect` with the composer's state, then `state` with the
  same keys whenever they change (its classes and `data-live-*`, the yes to
  models), at most every 150 ms. The chat draws its composer again as an
  answer starts and ends, and each new one connects again; a page that
  changes its address in place (`address:replaced`) connects again too, as
  the app drops a message whose address is no longer the page's.
  - `working`, `waiting`, `run`, `revision`, `startedAt`, `mark`: as the
    composer's own (section 13), the server's `LiveActivity::Run` and
    `Chat#live_mark`, opaque and nothing from the chat.
  - `csrfToken`: the page's, for registering the activity's token.
  - `acceptsFiles`: false while the composer is locked.
  - `dictates`: whether the composer's microphone is offered now (an install
    with a model to transcribe with, and the person's yes to their words
    going to models).
- **App to web**, replies to the latest `connect`:
  - `{action: "attach", files: [{name, type, data}]}`: files shared into the
    app (base64, as the composer's `attach`), uploaded like any file the
    composer takes. The app sends files only while the composer's latest
    `state` says `acceptsFiles`, and keeps them for the next New chat when
    it doesn't by the time the reply goes. A page whose state says
    `confirmsAttach: true` answers for them: the app adds an `id` to the
    attach and keeps the files in flight until the page's `attached`
    (below). A page without it (a server before 2026-11-20) is trusted
    with them as the reply goes, as before.
  - **Web to app, `attached`** `{id, taken, files: [{name, taken, reason}]}`,
    once per attach after every upload has settled, `files` in the attach's
    order: a file taken, `refused` (a kind or size it doesn't take) or
    `removed` (the person took it out) leaves the inbox; `locked` and
    `unavailable` wait to be handed again, to this composer once a `state`
    says it takes files (an answer that comes after that state hands them
    again at once, but only once per state, so a page that answers
    `unavailable` straight away isn't sent them in a loop); `failed` and
    any reason the app doesn't know wait
    for a New chat after another visit, so a failing upload isn't retried
    on the same page. The page answers while it stays alive, so files in
    flight go back to the inbox, for a New chat after it, when a
    visit starts, a page loads from scratch (a reload, a web content
    process loaded again after it died), its web view goes
    (`PageLoads`), or any web composer's `connect` or `state` comes once
    ten minutes have passed since the attach with no answer (each one
    checks; there's no timer, so until a message, a visit or a load, they
    stay in flight). Each
    shared file keeps an identity of its own, so an answer that comes late
    still takes out what the page took, even after the file was sent again. This closes the gap where a lock between the reply
    and the page acting on it lost the files (`ComposerInbox`).
  - `{action: "dictate"}`: the page clicks its microphone, so everything the
    button checks (the yes to models, credits, a recording already going)
    holds.
- **What the app does with it.** Live Activities follow the state exactly
  as they follow the composer's (`LiveActivities.noteState`, with the
  message's address). Files the share extension left and a widget's or a
  shortcut's Dictate (`chatwithwork://new-chat?shared=…&dictate=1`) wait in
  `ComposerInbox` for the next New chat's composer: on its `connect`, files
  when `acceptsFiles` (they wait for one that takes them otherwise), and
  Dictate when `dictates` (dropped otherwise, so a later New chat doesn't
  start listening by itself). A chat's composer connecting again meanwhile
  takes nothing. A New chat already on screen takes them without a visit,
  unless words were shared too: those come only in New chat's address
  (`/chats/new?text=`), so it's visited again.
- **The microphone.** Dictation records in the page (`getUserMedia`). The
  navigators' WebKit UI delegate (`WebUIController`, Hotwire Native's
  `WKUIController` subclassed) grants the microphone without WebKit's own
  prompt to this server's pages in the main frame, and refuses the camera
  and every other origin and frame; iOS asks once for the app
  (`NSMicrophoneUsageDescription`). `getUserMedia` needs a secure context:
  HTTPS, or `http://localhost`.
- **Files from the + menu.** The composer's file input
  (`<input type=file multiple>`, no `accept`) gets WebKit's own menu: Photo
  Library and Choose Files, and Take Photo or Video where there's a camera
  (`NSCameraUsageDescription`; the photo picker runs outside the app and
  needs no library access).

**Overlay layout (2026-10-29).** The server advertises `overlay: true` in
composer state when it supports scroll clearance. Only then does the app
float the composer over the page and reply `layout {height, width}` after
every `connect` and whenever its size changes. If the flag is absent or
false, the app keeps the page above the composer for older servers. `height` is the
whole native composer, including its own padding and lock or notice line,
but excluding the keyboard and system safe area. `width` is the full web
viewport width, not the narrower composer column on a tablet. Both use
the same native units (points on iOS, pixels on Android). The bridge
converts the height to CSS pixels with `height * innerWidth / width`,
sets `--native-composer-height`, and clears it when the composer leaves.
The conversation has that height plus 1.5rem of bottom padding; older apps
leave the variable unset and keep their previous clearance.

An optional `visible` state flag defaults to true. While a web modal
dialog is open, or the web composer is in a hidden tab (the side chats tab
of `/chats/<n>/beside`), the bridge sends false: native hides the composer, releases
its inset and reports layout height 0, while keeping the draft. Closing the
dialog restores the composer without taking focus from the page. This
applies to connector search, model consent and any other web modal.

Builds that register `composer` draw the chat's composer themselves. The web
composer (`#new_message`) carries `bridge--composer`
(`web/controllers/bridge/composer_controller.js`) and stays in the page,
hidden by native.css, so every rule it carries still holds: locks, who may
steer, the queue, files waiting for their scan, the model and web search.
native.css only hides it from sight, so the controller also sets
`aria-hidden="true"` on it whenever `data-bridge-components` names the composer: VoiceOver and TalkBack find the
app's field, never a second, invisible one. A lock's or a flash's line
(`lockReason`: out of credits, offline, files waiting) sits on its own opaque
notice above the box, in the box's surface and corners with a hairline edge,
so the conversation behind never shows through it.
The native composer floats over the conversation. The web view and the
composer both end above the keyboard, or the home indicator while it is
down. Only the rounded composer box and that notice have a surface; the conversation stays
visible and interactive through its clear margins.

### Messages

Web to app: `connect`, then `state` whenever something changes (an
upload's progress, a lock, an answer starting or ending), both with:

```json
{ "overlay": true, "visible": true, "placeholder": "Reply to Chat with Work", "text": "", "locked": false, "lockReason": null,
  "working": false, "stopping": false,
  "models": [{"name": "Gemini 3.8 Flash", "rate": "About 2 credits per answer", "selected": true, "searchesWeb": true}],
  "webSearch": {"on": false, "disabled": false, "note": "..."},
  "narrowing": {"title": "Narrow services", "note": "Everything connected"},
  "dictation": {"url": "/482139075/dictations"}, "csrfToken": "...",
  "attachments": [{"id": "7", "name": "plan.pdf", "size": "1.2 MB", "contentType": "application/pdf", "uploading": true, "progress": 40}],
  "acceptsFiles": true }
```

`webSearch` and `dictation` are `null` where the composer doesn't offer
them.

**Narrow services (2026-11-09).** `narrowing` is the web + menu's Narrow
services, which keeps a person's services to some of their accounts or
projects for this chat: its `title` ("Narrow services") and `note`, what it's
kept to now ("Everything connected", "Google Drive · alex@northwind.example"),
or `null`. The key is `null` where the web menu has no such item, and older
servers leave it out: either way the app shows no row. The + sheet draws it as
one row (`composer.narrow`, `line.3.horizontal.decrease`, the title with the
note under it) after the attachment tiles and web search, before "Changes";
the mode pill's sheet leaves it out. Choosing it closes the sheet and sends
`narrow`, which opens the web's dialog; while it's open `visible` is false, so
the app hides its composer as for any page dialog.

**Composer parity (2026-10-30).** Each model may also send `iconName`
(the model maker’s key), `icon` (the web asset’s absolute URL), and
`invertIcon`. Both apps bundle the exact web maker artwork for `anthropic`,
`openai`, `gemini`, `qwen`, `deepseek`, `mistral` and `xai`; unknown or absent
keys simply omit artwork. Only the web’s monochrome logos invert in dark
mode. An inference host never supplies the displayed brand.

`permissionModes` is absent or null when the viewer cannot choose a mode,
or while their lazy frame loads. Otherwise it is
`{selected, options: [{value, label, description, selected, disabled}]}`.
The native + sheet draws these labels and restrictions unchanged. Its normal
height follows the measured content; accessibility text sizes open the
large, scrollable sheet with wider attachment tiles and scaled icons. Its
`permissionMode` reply `{value}` clicks the existing enabled web radio;
new chats submit that choice with the first question. A returned choice
is rechecked against the latest state, so closing access while a sheet is
open cannot retain the older choice. The page and server remain the policy
authority for defaults, organization caps, drivers, guests and bot runs.
"+" stays the plain plus in every mode and always opens the full sheet, the
modes last under a "Changes" heading: the selected one has a check, disabled ones
are dimmed with the server's description saying why, and Allow everything's
icon is in `--negative-ink`. While the selected mode isn't `ask`, the bar shows
it as a pill (`composer.mode`) after the globe: Allow edits as `pencil` and
"Edits" in muted ink with a `--line-strong` outline and no fill, Allow
everything as `exclamationmark.octagon` and "Everything" in `--negative-ink` on
`--negative-wash` with a `--negative-edge` outline, any other value as the
server's full `label`. Its accessibility label is "Changes: " and the server's
label. It's a fully rounded 34-point plate in a 44-point target, follows Dynamic
Type without growing past the bar, and is dimmed and inert while `locked`. A tap
opens the same sheet with only the Changes section. It reads `permissionModes`
alone, so this needs no new key and older servers show no pill. Existing chats
keep the saved choice until the server returns its updated state.
Older servers omit these optional fields and retain the existing controls.

The native composer uses the web’s exact surface/ink tokens and all five
rainbow stops, with 70% opacity at rest and full opacity while editing.

**The rainbow (2026-11-01, glow 2026-11-19).** The composer is the app's
clearest mark, and it follows the web's `.composer` from `state` alone:
`locked`, `working` and `waiting` need nothing new, and focus is the app's
field taking the keyboard (the web's `:focus-within`). A 2-point edge at 70%
(full with focus, 60% locked); a glow at 16% (30% with focus, 5% locked, 8%
locked with focus) that is the edge blurred, as the web's has been since
2026-11-19: the same box (inset 0, the box's 20-point corners), the same
gradient at the same size and place, blurred by 22. While `working` both flow
to the right, one loop of `--rainbow-loop` (two box widths) in 5 seconds,
linear, by one animation with one begin time, so the glow beside any point of
the edge is that point's colour. While `waiting` both are amber and still,
the glow at 14% (30% with focus), outranking `working` and the lock. At rest
nothing moves; the flow also stops off screen and in the background. Reduce
Motion leaves both on the loop's first frame, as the web's reduced motion
does, and drops the 0.22-second fades. Increase Contrast keeps the edge at
full opacity in every state (the web has no such rule; the glow stays).
The glow's shape is blurred once for a width and cached (`ComposerGlow`, an
alpha mask over a gradient layer), so typing, the keyboard, states and themes
never blur. Colours are `--rainbow`, `--rainbow-loop`, `--attention` and
`--shadow-float`: change them on the web first.



**The yes before the first question (2026-10-27).** Before anything a
person sends goes to a model, the page asks them once, in a dialog of its
own over the chat (the server's `docs/model-consent.md`), naming the
companies that run the models and where. The app needs nothing for it: a
`send` puts the words in the web composer as always, and the web composer
waits for the dialog before it submits. Agree sends them; Not now sends
nothing and the page connects again, so the reply to `connect` carries the
words as `text` and the app's empty field takes them back. Until the
person agrees, `dictation` is `null` (dictation goes to a model too), and a
`state` brings it back once they do. A dictation posted anyway is refused
with `403` and `{error, model_consent: true}`, whose `error` the app shows
like any other. `text` is what the web composer already holds (a shared link, a
restored draft), files left out: the app starts an empty field with it.
A suggestion pressed on the page (New chat's, Decisions' All clear's)
connects again with the suggestion's words as `text` and `fill: true`
(2026-11-20): the app puts them in its field in place of what's there,
never joined to a kept draft, the caret after them, and gives the field the
keyboard, as the web's composer takes the words and the focus
(`ComposerController.takePending`). Builds before `fill` take the words as
from any `connect`, into an empty field. Each new web composer (a chat draws it again as an answer starts and ends)
connects again, and the app always answers the latest `connect`.

App to web, as replies to `connect`, `{action, ...}`:

| Action | Data | Does |
|---|---|---|
| `send` | `{text}` | puts the words (and the files already attached) in the web composer and sends; while `working` that steers the answer, or waits where the person may not steer it. The app doesn't send while a file uploads. |
| `stop` | | the running answer's Stop |
| `model` | `{index}` | picks `models[index]` |
| `permissionMode` | `{value}` | clicks an enabled permission-mode radio in the viewer’s web composer |
| `webSearch` | `{on}` | switches web search |
| `narrow` | | opens Narrow services, the web's dialog (`visible` goes false while it's open) |
| `attach` | `{files: [{name, type, data}]}` | uploads files the app picked, photographed or scanned (`data` base64) like any file the composer takes |
| `remove` | `{id}` | takes a file out |
| `text` | `{text}` | dictated words, for the web composer too |
| `layout` | `{height, width}` | native overlay height and full web viewport width in the same units; leaves scroll clearance below the conversation |

### What the app draws

- The field, with `placeholder`, growing to about five lines. Locked: the
  field disabled and `lockReason` above it.
- The files on their way as chips with their progress and a remove button.
- The controls, one tap each as in the web's bar, each the web's touch
  button (a 34-point square in a 44-point target), left to right: "+" (always
  there, disabled while locked or holding nothing), the microphone
  (`composer.dictate`, while `dictation` isn't `null`; disabled while
  locked), the web search globe (`composer.webSearch`, while `webSearch`
  isn't `null`: the web's Phosphor globe, "Search the web", On or Off,
  sends `webSearch` with the opposite of `on`, waiting for the page's next
  state before accepting another tap; muted when off, ink on a pressed
  square when on; faint where `disabled`, and a tap then shows `note`;
  turning it on shows `note` above the composer for a moment, since it says
  where searches go), the permission mode's pill (`composer.mode`, unless the
  mode is `ask`, see above), the model (a menu of `models`, hidden while locked
  or working), and Send, the ink square. The name gives way first: beside a
  pill it goes once only a few letters would show, leaving the logo, so Send
  and the pill always stay in the bar. Where the bar is narrower than 340
  points (an iPhone SE or mini; the web folds at 384, but its bar always holds
  the permission mode's button), the globe folds into "+", which wears a small globe (`composer.plus.webSearch`, the
  web's `.chat-prompt__attach-badge`) while `on`. While `working` and the
  field is empty, Stop ("Stop response", sends `stop`) stands in Send's
  place, the ink square inside the web's turning rainbow ring (still under
  Reduce Motion); once there are words or files, Send shows beside it as
  the subtle button, steering the answer, and an emptied field leaves Stop
  alone again. Stop is disabled while `stopping`, its ring grey and slow. A
  light haptic on Send, a firmer one on Stop.
- "+" opens a sheet: the latest photos in a row where library access is already
  granted (the system photo picker and camera work without it), Camera, Photos (`PHPickerViewController`), Files and Scan
  (VisionKit's document camera, the pages sent as one PDF), and, where the
  globe folded, "Search the web" with its `note` and a switch
  (`composer.webSearchSwitch`) that sends `webSearch` and leaves the sheet
  open, as the web's "+" holds only what its bar has no room for; then
  Narrow services (`composer.narrow`) while `narrowing` isn't `null`.
- The permission modes follow attachments in the scrollable + sheet, and the
  pill opens them alone.
  Attaching from a connected service is not drawn yet. Photos go as JPEGs at
  most 2560 pixels on their longest side; files over 25 MB are refused with
  a note to attach them from a computer.

### Dictation

The app records itself, AAC in an `.m4a` (`audio/mp4`), at most five
minutes. While it listens and while it transcribes, dictation takes the
field's place, as the web composer's `[data-dictating]` line does, since
nobody types meanwhile: a live dot and "Listening", the microphone's level
as bars across the composer, newest on the right (still bars lit to the
level under Reduce Motion), and the time listened (`0:12`); then
"Transcribing…" with the waveform faded (`composer.dictation`, read by VoiceOver as one
element with the time in words). A stop button sits in Send's place and a
cancel button on the left; the rest of the bar steps aside. The field
comes back, with the words, once they're transcribed. It posts the
recording as the multipart field `audio` to `{base}{dictation.url}` with the web view's cookies, `X-CSRF-Token:
csrfToken` and `Accept: application/json`. `200 {text}` puts the words in
the field and sends `text`. A recording the server refuses for itself
(400, 413, 415 with its `{error}`) is deleted and the server's words show
above the composer. Anything else (no connection, the proxy's own 504
after 30 seconds, 403, 429, 502) keeps the recording on the phone with the
draft: the line says "Couldn't transcribe." (or the server's `{error}`) in
negative ink, with Discard (`composer.discardDictation`, a trash can) where
cancel is and Try again (`arrow.clockwise`) where Send is, until one is
pressed. It stays through the background. Never the system's speech
recognizers. Cancellation stops the upload task and invalidates its generation,
so a late transcript cannot change the draft or end a newer recording.
Recordings shorter than half a second or with no sustained measured signal
above 0.02 for 300 ms stay on the phone and are deleted. The threshold matches
the web's silence gate; missing metering leaves transcription available.

## 13. Live Activities, widgets and sharing

### Live Activities

While a chat's composer says `working`, the app keeps a Live Activity for
it (ActivityKit, push type `token`), which iOS shows once the person leaves
the app: the organization, current work and a timer since it
started. (ActivityKit starts activities only while the app is in front, so
the app starts it as the answer starts, not as the person leaves.) Its pushes
carry nothing from the chat. It registers the activity's push token with the
server:

```
POST /:account/chats/:number/live_activity
Content-Type: application/json, X-CSRF-Token: <the composer's csrfToken>, the web view's cookies
{ "live_activity": { "token": "<hex>", "app_id": "com.chatwithwork.app", "environment": "sandbox" | "production", "run": "<the composer's run>" } }
```

**The chat's title (2026-11-18).** The card's top line is the chat's title,
or a bot's name and the title (` · `, cut short on one line), or "New chat",
where the organization's name went. No push may carry it, and a Live
Activity's pushes update it without running the app's code, so the app asks
for it with the web session before it starts the activity, and starts it with
the title in `attributes.title`, which ActivityKit keeps on the phone:

```
GET /:account/chats/:number/live_activity
Accept: application/json, the web view's cookies

{ "title": "Q3 renewal plan", "bot": "Morning plan", "titled": true }
```

`titled` is false while the chat has none yet ("New chat"); an empty object
means the person turned off "Show the chat and its answer", and the
organization's name heads the card as before. The app asks each time it
starts an activity and waits at most 0.8 seconds for the answer, since
ActivityKit starts activities only in front; it never uses a title asked for
before, as the person may have turned "Show the chat and its answer" off
since. If the answer doesn't come in time, or the app leaves the screen
first, the card starts without the title. After a failure (an older server's
404) it asks again only after 30 seconds. Attributes can't change, so a
title summarized after the activity started (a new chat's first answer)
shows from the chat's next answer on. The Lock Screen and the Dynamic
Island's expanded view show it; compact and minimal keep the mark and the
state.

**Runs (2026-10-31).** While the composer says `working` or `waiting`, its state
also says `run`, `revision`, `startedAt` (unix seconds) and `mark` (`chat`, a person's chat, which draws Chat with Work's logo, or `bot`), null otherwise, and
absent on an older server. A run is one turn: a question until it's answered, through
steering and waits for the person. A new question or a retry is a new run.
`run` is opaque and content-free, `revision` orders everything within it, and
the start never changes within it, so the activity's timer is the answer's.
Both APNs events carry them too, as optional `run`, `revision` and
`started_at` in the content state, and `201` answers with `id`, `run`,
`revision` and `started_at`. `409` means the named run is over (the answer
ended before the token arrived): the app ends its activity, since no push
would. An app that sends no `run` follows as before.

Only an answer, a failure or a stop ends an activity. `approval_waiting` and
`input_requested` are `update` events at priority 10, with `waiting_since`, and
the activity carries on when the answer does: ending it would take it off the
Dynamic Island, and iOS can't start one from the background. In front, the app
leaves it alone while the composer says `waiting`. The stale date is 10
minutes, and the server repeats the state every 4 minutes with `heard_at`.
Also optional, and content-free, for the design to draw: `service`, `services`,
`trail`, `pace`, `agents`.

An activity belongs to one run for life (`attributes.run`). Apple delivers a
push only to the activity whose token it is, so a late push for an old answer
can't reach a newer activity, and the server checks every event against the
run and revision before sending it. A chat's next run replaces the last run's
activity, even an ended one still on the Lock Screen. When a person dismisses
a working activity (`activityStateUpdates`, `.dismissed` straight from active
or stale, not after the app or the server ended it) that run stays dismissed,
across launches, and a later run starts. Signing out or losing the session
ends every activity, cancels registrations under way, ignores any composer
state still arriving from the old web view, and forgets those dismissals.

While the answer runs, the server pushes what it's doing (2026-10-26): event
`update` at `apns-priority` 5 (which Apple doesn't count against the app's
budget), at most every 3 seconds, with a `stale-date` 10 minutes ahead, and the
content state `{phase: "answering", message, step, steps, recent_steps}`: `message` the
step it's on in the words of the chat's activity line ("Searching Todoist",
"Reading 3 files in Drive", "Running code", "Writing the answer", or
"Answering" between steps), `step` its kind for the app's symbol (`search`,
`list`, `read`, `use`, `plan`, `run`, `ask`, `write`, `answer`), and `steps`
how many it took so far. Never a query, file name, title or text, and an MCP
server or computer only as "an MCP server" or "a computer". Builds that read
only `phase` and `message` show the step's words too.

`recent_steps` is optional and no longer drawn; builds before Open Road read
it. `trail` is one letter per step, oldest first (`s` search, `l` list, `r`
read, `u` use, `p` plan, `x` run, `a` ask, `w` write), upper case where a
result failed or the person turned it down. `pace` is one digit per character
of `trail`, in the same order and cut to the same steps: how long the step took,
`1` under 2 seconds, `2` under 10, `3` under 60, `4` a minute or more. A tick is
as tall as its digit, in four sizes. With `pace` absent, a different length from
`trail`, or holding anything else, every tick is one even height. `service` and
`services` are
built-in keys (`slack`, `google_drive`), or `mcp` and `computer`, never a name
a person gave one. A key the app has no logo for draws as a neutral dot.
`agents` is how many agents run at once, from 2. These are observed work, not
planned stages or proof of success. An older server that omits them gets even
ticks counted from `steps`. No customer text is added.

The server ends it when the answer ends, with an APNs `liveactivity` push,
event `end`, content state `{phase, message}`: `phase` is `answered`,
`failed` or `stopped` (the person's
Stop, or out of credits), `message` generic words for it, shown on the Lock
Screen for 15 minutes. The app shows the message, or its own words for the
phase. A tap opens the chat (`chatwithwork://open?path=/482139075/chats/42`).
The app also ends it itself when that chat's composer says it's done while
the person is in the app; in the background it leaves the end to the
server's push. The activity's attributes are `ChatActivityAttributes` in
`Shared/`.

An end push today carries only `phase`, `message`, `run`, `revision`,
`started_at` and `heard_at`, and an ended activity shows only what its last
content state says. So the app draws the end without a step count, ticks or
stops: the road closes with no history on it, and the fixed total is `heard_at`
minus `started_at`. If the end push also carries `steps`, `trail` and
`services`, the app draws them with no change. No total is inferred without
both times.

**Presentation: Open Road (2026-10-31).** `OpenRoad` (`Shared/`) works out what
to draw, `Widgets/LiveActivity/` draws it. A small bot stands on a road it lays
down as it works. The bot's place never follows progress, the road ahead fades
to nothing, and our logo appears only on arrival, so nothing pretends to know
the distance: no percentage, ETA, planned stage or checkmark. The card is always
dark. While it works the only colours are the rainbow and the service logos;
amber means the person is needed, green that it finished, orange that it
failed, grey that it stopped or went quiet.

| State | When | Pose | Words | Clock |
| --- | --- | --- | --- | --- |
| Starting | `answering`, no steps, step `answer` or none | `thinking` | Starting | from the start |
| Working | `answering` | by `step` | `message`, with the service's logo | from the start |
| Agents | `agents` 2 or more | up to three small bots thinking, each another frame, then `+n` | `message` | from the start |
| Writing | `step` `write` | `writing` | `message` | from the start |
| Decision | `approval_waiting` | `asking`, holding up an amber card with the service's logo | Approve a change, in the service | from `waiting_since` |
| Input | `input_requested` | `asking`, holding up the card, with `?` where no service is named | A question for you | from `waiting_since` |
| Finished | `answered` | `done` | Answer ready | fixed total |
| Failed | `failed` | `failed` (flat eyes), a broken road | Couldn't finish | none |
| Stopped | `stopped` | `failed` | Stopped | fixed total |
| Stale | `context.isStale` while working, or a phase this build doesn't know | `failed`, lines only | Last heard 14:27 | none |

**The bot's poses (2026-11-30).** The bot stands in the server's poses
(`BotMark::Pose`, the Rails app's `docs/ui/native-apps.md`, "What a bot is
doing, on the phones"): nine little scenes of the bot with the thing it works
with in front of it, drawn in place of the bot, never beside it. A working
step picks its pose as `BotMark::Pose::STEPS` does (`answer` and `run` think,
`search` searches, `list` and `read` read, `use` uses, `write` and `make`
write, `plan` plans, `ask` asks; `OpenRoad.stepPoses`), and a wait asks. The
squares are the server's own: `script/bot-poses` runs `BotMark::Pose.export`
in a checkout of the Rails app (`CHATWITHWORK`, `../chatwithwork` by default)
and writes `Widgets/LiveActivity/BotPoses.json` (each pose's pace, width, and
each frame's squares by kind as path runs, with `small`, the bot alone with
its eyes); `BotPosesTests` checks it against `OpenRoad`. Run it whenever the
server's poses change and commit the result; never edit the JSON by hand.
`BotPoses` (`Shared/`) reads it and `BotMark` (`BotPixels.swift`) draws the
five kinds as the web does: the bubble and the bot's squares on its paper,
things on white, ink black, faded ink black at 30%, the same on the card and
the Island. The scene draws on marks 42 points tall or more (the Lock
Screen's and the expanded Island's bot); smaller ones (the compact and
minimal Island, the Watch and CarPlay) draw `small`. Every surface holds the
pose's first frame: a Live Activity is archived and redrawn only when its
content changes, the Island too, so a `TimelineView` stepping at the pose's
pace froze on whichever frame showed when it was archived (iOS 27.2
simulator, `TEST_RUNNER_CWW_ACTIVITY_REPEAT` pictures 0.3 seconds apart all
alike). The three small bots of a fork each hold another frame of thinking.
Always-On draws the pose's lines alone.

An ended state never shows stale, and a wait stays amber when stale: the wait
is still true. During a wait the road ahead dims to dashes; on a card, an MCP
server or computer shows its generic glyph, and a change with no service a pen.
The pose changes only on content updates, never between pushes. A
decision makes one buzz, the existing waiting push: the activity's update
carries no `alert`. Its link opens the chat and never approves anything. The
Island shows bot and logo with the clock in compact, or bot and `×3` for agents
(just `12` from 10 up, clear of the camera), the bot alone in minimal, and the Lock Screen's content expanded. Largest Dynamic Type drops the road and
keeps bot, words, clock and band, capped at Accessibility 3. Always-On draws the
pose's lines alone and greys the rainbow, and amber stays amber. The Watch's and
CarPlay's small family shows bot, words and clock, or "Open on your phone" for
a wait. Geist, Geist Mono and a digits-only Unbounded with tabular figures are
bundled in the widget extension only (OFL, `Widgets/Fonts`), with the built-in
services' logos in its catalog; `script/live-activity-assets` rebuilds both
from the Rails app's assets.

Debug builds support `-CWWLiveActivityPreview <scenario>` for synthetic
system-surface previews without push credentials: `starting`, `working`, `deep`,
`paced`, `agents`, `agents_2`, `agents_4`, `agents_7`, `agents_12`, `writing`,
`thinking`, `searching`, `reading`, `using`, `planning` (one per pose),
`decision`, `decision_mcp`, `decision_computer`, `input`, `input_plain`,
`finished`, `failed`,
`stopped`, `quiet`, `legacy`, `long`, `mcp`, the `*_bare` ends (what an end push
carries today), `stale`, and `minimal` or `minimal_<scenario>`, which start two
activities. `LiveActivityPresentationTests` captures the Lock Screen and the
Island. Set `TEST_RUNNER_CWW_ACTIVITY_SCENARIOS` to a comma-separated subset,
and `TEST_RUNNER_CWW_UI_TEST_SHOTS` to a folder for its pictures
(`TEST_RUNNER_CWW_ACTIVITY_REPEAT` adds that many Island pictures 0.3
seconds apart, to see a pose step). Two activities
of one app stay compact: the Island turns minimal only beside another app's, so
a copy of the app under another bundle id, running its own preview, shows it.
Change appearance or text size and reboot the simulator before capturing, or
SpringBoard may not present the activity. The opt-in
ActivityKit cleanup integration check (`TEST_RUNNER_CWW_TEST_ACTIVITYKIT=1`)
needs a foreground simulator that allows Live Activities; normal unit runs do
not request a system activity.

### Widgets and the app's links

The widget extension (`Widgets/`, `ChatWithWorkWidgets`) adds "Ask Chat
with Work" in small, medium and the Lock Screen's circle: static, with
nothing from the person's chats. It opens the app's own links, which the
app registers as its URL scheme (`CWW_CALLBACK_SCHEME`, `chatwithwork`):

| Link | Opens |
|---|---|
| `chatwithwork://new-chat` | a new chat in the last list chosen |
| `chatwithwork://new-chat?dictate=1` | a new chat that starts listening as its composer connects |
| `chatwithwork://new-chat?title=&text=&url=` | a new chat with those words in its composer, never sent: `/chats/new?title=&text=&url=` (the server fills its composer), and the native field too |
| `chatwithwork://new-chat?shared=<uuid>` | a new chat that attaches the files the share extension left under that name |
| `chatwithwork://open?path=/482139075/chats/42` | that page of this server, a chat as the root |

A new chat already on screen takes the words, files and dictation as it
is, without loading again. `sign-in` and `handoff` are the browser sheet's
callbacks (section 10) and open nothing.

### Shortcuts

New chat, New bot and Decisions, by these names on both platforms, reach
their pages from outside the app. iOS offers them as App Shortcuts
(`ChatWithWorkShortcuts`: the Shortcuts app, Spotlight, the Action Button and
Siri's phrases) and as the Home Screen's quick actions, on a long press of the
icon (`UIApplicationShortcutItems`); Android as its launcher shortcuts. Nothing
changes on the server: they open the pages it already has, as any link does.

| Shortcut | Opens |
|---|---|
| New chat | `/:account/chats/new` (the list last chosen, as the app's own New chat), a place, the root (the navigator starts on it on a cold start), with the composer focused and its microphone one tap away; it never starts listening |
| New bot | `/:account/bots/new` (`bots.new_url` of the Bots view's list, once the sidebar said), pushed over what's on screen |
| Decisions | `/:account/decisions`, the root |

They open in the organization on screen or the last one used; with neither
(signed in moments ago), the unprefixed path, which the server redirects into
the one the person used last. Signed out, the sign-in sheet comes first and
the page follows, also when a shortcut's own visit finds the session gone. They
take no words, so nothing reaches a model except through the composer.

### The share extension

"Chat with Work" in the share sheet (`ShareExtension/`,
`ChatWithWorkShare`) takes text, a web link, and up to ten images or
files. Text and links go into the `new-chat` link as `text`, `url` and
`title`; files (at most 25 MB each) go into the app group's container
(`CWW_APP_GROUP`, `group.com.chatwithwork.app` and the staging and debug
builds' own), one folder per share, whose name the link carries as
`shared`. The app reads and deletes it, and hands the files to the
composer with `attach` once it connects.

## Testing the contract

- **The playground** (`Playground/server.py` in the iOS repo) implements this
  contract with fixture pages, so it shows what each section should produce,
  and the app's UI tests run against it.
- **The app against your Rails app**: `bin/dev` binds to `0.0.0.0`; build the
  Debug app with `CWW_BASE_URL = http:/$()/<your-computer>.local:3000` in
  `Config/Local.xcconfig`, or launch it with
  `-CWWBaseURL http://<your-computer>.local:3000`.
- **Rails tests**: request tests with the app's user agent
  (`"Mozilla/5.0 (iPhone) Chat with Work; platform=ios; version=1.0.0; build=1; Hotwire Native iOS; Turbo Native iOS; bridge-components: [button menu toast]"`)
  for the 401, the recede after sign-in, the sign-in redirect after sign-out,
  the titles, and the hidden chrome; and that a browser user agent sees none
  of it.
