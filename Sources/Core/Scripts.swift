import Foundation

/// JavaScript injected into pages. The scripts themselves are in shared/scripts and are the same
/// for every port; scripts/gen-shared.py compiles them into `Shared` when build.sh runs.
enum Scripts {
    /// Reports whether an editable element has focus, so the app can switch to insert mode.
    static let focus = Shared.focus

    /// Scrolling and link hints. Main frame only.
    static let page = Shared.page

    /// Body for callAsyncJavaScript; needs the argument `key`. Returns "name|categoryKey" or "".
    static let jiraStatus = Shared.jiraStatus

    /// Skips YouTube's video ads; does nothing on other sites. All frames, for embedded players.
    static let youtube = Shared.youtube

    /// Reports whether a frame plays something with sound, and starts it again on request. All frames.
    static let media = Shared.media

    /// Tells docs.google.com the browser is Chrome, so it draws documents at full resolution
    /// (`sharpGoogleDocs`). The only script that runs in the page's own world: it holds nothing
    /// of Lean. All frames, for documents embedded in other sites.
    static let googleDocs = Shared.googleDocs

    /// Jira and Confluence (`*.atlassian.net`): their tooltips and other layers (Atlaskit portals)
    /// stay above the page. In WebKit a tooltip was at times drawn under the strip of the issue's
    /// background picture; its own compositing layer (`will-change`) keeps it on top. Positions
    /// are not touched: Atlaskit places its layers with transforms, which stay as they are.
    static let atlassianLayers = """
        (function(){try{if(!/(^|\\.)atlassian\\.net$/.test(location.hostname)){return;}
        var s=new CSSStyleSheet();
        s.replaceSync('.atlaskit-portal{z-index:2147483000!important}[role=tooltip]{will-change:transform}');
        document.adoptedStyleSheets=Array.from(document.adoptedStyleSheets).concat([s]);}catch(e){}})()
        """

    /// Adds (`on`) or removes a stylesheet with the theme colours (`paintPages`). A constructed
    /// stylesheet is used because a page's content security policy can block injected <style>
    /// elements. Colours are "#rrggbb"; `field` is the background of inputs and buttons.
    static func paint(on: Bool, background bg: String, foreground fg: String, dim: String,
                      accent: String, field: String) -> String {
        let all = "html,body,body *:not(img):not(video):not(canvas):not(svg):not(svg *)"
        // Layers that must stay see-through keep their own background: video players (the box
        // the video sits in, controls, captions, YouTube's hover players such as
        // `ytdInlinePlayerPoolPlayer`, hence any case) and YouTube's hover and click feedback
        // (`yt-interaction`, `yt-touch-feedback-shape`), which lies over whole rows, thumbnails
        // and buttons. Painted, they hide what is below.
        let clear = ":not([class*=player i]):not([class*=player i] *):not([id*=player i]):not([id*=player i] *)"
            + ":not(yt-interaction):not(yt-touch-feedback-shape)"
        let css = "\(all){color:\(fg)!important;border-color:\(dim)!important}"
            + "\(all)\(clear){background-color:\(bg)!important}"
            // :not(#leanx) only raises the specificity above the rules before.
            + "a:not(#leanx),a:not(#leanx) *{color:\(accent)!important}"
            + ":is(input,textarea,select,button):not(#leanx)\(clear){background-color:\(field)!important}"
        return """
        (function(){try{var d=document,old=window.__leanPaintSheet;
        var list=Array.from(d.adoptedStyleSheets).filter(function(s){return s!==old;});
        window.__leanPaintSheet=null;
        if(\(on)){var s=new CSSStyleSheet();s.replaceSync('\(css)');window.__leanPaintSheet=s;list.push(s);}
        d.adoptedStyleSheets=list;}catch(e){}})()
        """
    }

    /// `text` as a JavaScript string literal, for putting a typed key into a script call.
    static func literal(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let list = String(data: data, encoding: .utf8) else { return "''" }
        return String(list.dropFirst().dropLast())
    }
}
