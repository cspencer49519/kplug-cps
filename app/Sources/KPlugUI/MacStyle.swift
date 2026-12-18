/// The app's look for the editor page: a Mac window instead of a web page. A toolbar across the top, a source list on
/// the left and the table filling the rest, at the density of a Mac app. It follows the system's light or dark
/// appearance and accent colour. Added after the page's own stylesheets, so it wins over them.
enum MacStyle {
    static let css = #"""
    /* The website around the editor. */
    .site-header, .page-head, .creator-wrap, .site-footer, .skip, #editor .ed-head select[aria-label] { display: none !important; }

    :root:root:root {
        color-scheme: light dark;
        --font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
        --font-display: var(--font-sans);
        --font-mono: ui-monospace, "SF Mono", Menlo, monospace;
        --font-size: 13px;
        --line: 1.35;
        --text-sm: 12px;
        --text-xs: 11px;
        --radius: 8px;
        --radius-sm: 6px;
        --accent: #007aff;
        --accent-text: #fff;
        --window: #ececec;
        --sidebar: #e3e3e6;
        --bg: #ffffff;
        --surface: #ffffff;
        --surface-2: #f4f4f6;
        --row-alt: #f5f5f7;
        --text: #1d1d1f;
        --muted: #6e6e73;
        --faint: #8e8e93;
        --border: rgb(0 0 0 / 12%);
        --control: #ffffff;
        --control-border: rgb(0 0 0 / 14%);
        --control-shadow: 0 0.5px 1.5px rgb(0 0 0 / 18%);
        --link: var(--accent);
        --focus: var(--accent);
        --ok: #1f8a3b; --ok-soft: #e4f4e8;
        --warn: #a15c00; --warn-soft: #fdf1dd;
        --bad: #d70015; --bad-soft: #fde7e8;
        --info-soft: #e8f0fd;
        --shadow: 0 10px 30px rgb(0 0 0 / 18%), 0 0 0 0.5px rgb(0 0 0 / 15%);
    }
    @supports (color: -apple-system-control-accent) {
        :root:root:root { --accent: -apple-system-control-accent; }
    }
    @media (prefers-color-scheme: dark) {
        :root:root:root {
            --window: #2a2a2c;
            --sidebar: #232325;
            --bg: #1c1c1e;
            --surface: #1c1c1e;
            --surface-2: #2c2c2e;
            --row-alt: #232325;
            --text: #f5f5f7;
            --muted: #a1a1a6;
            --faint: #7c7c80;
            --border: rgb(255 255 255 / 11%);
            --control: rgb(255 255 255 / 12%);
            --control-border: rgb(255 255 255 / 6%);
            --control-shadow: 0 0.5px 1px rgb(0 0 0 / 40%);
            --ok: #32d74b; --ok-soft: #1d3322;
            --warn: #ffb340; --warn-soft: #3a2c14;
            --bad: #ff6961; --bad-soft: #3d1c1c;
            --info-soft: #1b2a40;
            --shadow: 0 12px 34px rgb(0 0 0 / 50%), 0 0 0 0.5px rgb(255 255 255 / 14%);
        }
    }
    :root:root:root { --accent-soft: color-mix(in srgb, var(--accent) 16%, transparent); }

    html, body { height: 100%; margin: 0; overflow: hidden; background: var(--window); }
    body { font: var(--font-size)/var(--line) var(--font-sans); color: var(--text); -webkit-font-smoothing: antialiased; }
    h1, h2, h3, h4 { font-family: var(--font-sans); letter-spacing: normal; }
    main > section.wrap.section:has(#editor) { max-width: none !important; margin: 0 !important; padding: 0 !important; }
    ::selection { background: var(--accent-soft); }

    /* The window: toolbar, messages, then the source list beside the table. */
    html #editor.editor {
        display: grid !important; height: 100vh; gap: 0 !important;
        grid-template-columns: 170px minmax(0, 1fr) !important;
        grid-template-rows: auto auto minmax(0, 1fr);
        grid-template-areas: "head head" "msg msg" "tabs view";
    }
    #editor .ed-head {
        grid-area: head; display: flex; flex-wrap: nowrap; align-items: center; gap: 8px; min-width: 0;
        padding: 6px 10px; margin: 0; background: var(--window); border: 0; border-bottom: 1px solid var(--border); border-radius: 0;
    }
    #editor .ed-toolbar { display: flex; flex-wrap: nowrap; gap: 14px; align-items: center; padding: 0; }
    #editor .ed-group { flex-wrap: nowrap; gap: 6px; }
    #editor .ed-status {
        flex: 1 1 auto; min-width: 0; text-align: end; color: var(--muted); font-size: var(--text-xs);
        white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    #editor .ed-messages { grid-area: msg; }
    #editor .ed-messages:empty { display: none; }
    #editor .ed-messages .notice {
        display: flex; align-items: center; flex-wrap: wrap; gap: 2px 10px; margin: 0; border-radius: 0; border-left: 0;
        border-bottom: 1px solid var(--border); padding: 4px 6px 4px 12px;
    }
    #editor .ed-messages .notice p { margin: 0; flex: 1 1 auto; }
    #editor .ed-dismiss { position: static; order: 2; margin-left: auto; height: 20px; min-height: 0; width: 22px; padding: 0; font-size: 15px; color: var(--muted); }

    /* The source list. */
    #editor .ed-tabs {
        grid-area: tabs; position: static !important; align-self: stretch !important; display: flex; flex-direction: column; flex-wrap: nowrap; gap: 1px;
        max-height: none !important; overflow: auto; margin: 0; padding: 8px 8px; border: 0; border-right: 1px solid var(--border);
        border-radius: 0; background: var(--sidebar);
    }
    #editor .ed-tabs button {
        display: flex; align-items: center; justify-content: space-between; gap: 6px; width: 100%;
        padding: 4px 8px; border: 0; border-radius: 5px; color: var(--text); font-weight: 400; font-size: 13px;
        white-space: nowrap; text-align: start;
    }
    #editor .ed-tabs button:hover { background: rgb(127 127 127 / 12%); }
    #editor .ed-tabs button[aria-selected="true"] { background: var(--accent-soft); color: var(--text); font-weight: 500; }
    #editor .ed-tabs button.has-errors { color: var(--bad); }
    #editor .ed-count { margin: 0; padding: 0 6px; border-radius: 999px; background: rgb(127 127 127 / 16%); color: var(--muted); font: 500 11px/16px var(--font-sans); font-variant-numeric: tabular-nums; }

    /* The content beside it. */
    #editor .ed-view {
        grid-area: view; align-self: stretch !important; min-height: 0; overflow: auto; margin: 0; padding: 8px 12px 12px; border: 0; border-radius: 0;
        background: var(--bg); animation: none !important;
    }
    #editor .ed-view:has(> .grid-wrap) { display: flex; flex-direction: column; gap: 8px; overflow: hidden; }
    #editor .ed-bar { flex-wrap: nowrap; gap: 8px; margin: 0 0 8px; }
    #editor .ed-view:has(> .grid-wrap) .ed-bar { margin: 0; }
    #editor .ed-actions { flex-wrap: wrap; gap: 2px; }
    #editor .ed-actions .btn { padding: 0 8px; font-size: 12px; }
    #editor .ed-actions .btn-quiet { padding: 0 6px; }
    #editor .ed-filter { flex: 0 1 150px; min-width: 90px; height: 24px; padding: 0 8px; border-radius: 6px; background: var(--control); border: 1px solid var(--control-border); font-size: 12px; }

    /* Buttons, as Mac push buttons. */
    .btn, #editor .ed-menu > summary.btn {
        min-height: 24px; height: 24px; padding: 0 10px; gap: 4px; border-radius: 6px; font: 500 12.5px/1 var(--font-sans);
        background: var(--control); color: var(--text); border: 0.5px solid var(--control-border); box-shadow: var(--control-shadow);
        transition: none !important; transform: none !important;
    }
    .btn:hover { background: var(--control); filter: brightness(0.97); }
    .btn:active { filter: brightness(0.92); }
    .btn-primary, .btn-primary:hover { background: var(--accent); color: var(--accent-text); border-color: transparent; }
    .btn-quiet { background: transparent; border-color: transparent; box-shadow: none; color: var(--text); }
    .btn-quiet:hover { background: rgb(127 127 127 / 14%); filter: none; }
    .btn-danger { color: var(--bad); border-color: var(--control-border); }
    .btn:disabled { opacity: 0.4; filter: none; }
    .btn:focus-visible, input:focus-visible, select:focus-visible { outline: 3px solid var(--accent-soft); outline-offset: 0; }
    #editor .ed-menu-list { padding: 4px; gap: 0; border-radius: 8px; border: 0.5px solid var(--border); background: var(--surface); box-shadow: var(--shadow); min-width: 14rem; }
    #editor .ed-menu-list .btn { box-shadow: none; background: transparent; border: 0; width: 100%; justify-content: flex-start; font-weight: 400; }
    #editor .ed-menu-list .btn:hover { background: var(--accent); color: var(--accent-text); filter: none; }

    /* Tables. */
    #editor .grid-wrap { flex: 1 1 auto; min-height: 0; max-height: none; border: 1px solid var(--border); border-radius: 6px; background: var(--surface); }
    table.grid { font-size: 12px; }
    table.grid th, table.grid td { padding: 2px 8px; border-bottom: 0; line-height: 18px; }
    table.grid tbody tr:nth-child(even) td { background: var(--row-alt); }
    table.grid thead th { background: var(--surface); box-shadow: inset 0 -1px 0 var(--border); font-family: var(--font-sans); }
    .grid-sort { padding: 4px 8px; font: 500 11.5px var(--font-sans); color: var(--muted); }
    table.grid tr.selected td, table.grid tbody tr.selected:nth-child(even) td { background: var(--accent-soft); }
    table.grid td.c-num { font-variant-numeric: tabular-nums; }
    table.grid td.c-na { background-image: none !important; color: transparent; }
    table.grid td:focus { outline: 2px solid var(--accent); outline-offset: -2px; border-radius: 2px; }
    .grid-check, .grid-open { width: 26px; padding: 0 4px !important; }
    .grid-open .btn-quiet { height: 18px; min-height: 0; padding: 0 2px; }
    th, td { border-bottom: 1px solid var(--border); }
    .table-wrap { border-radius: 6px; }
    thead th { background: var(--surface-2); font-size: 11.5px; font-weight: 500; color: var(--muted); }
    input[type="checkbox"] { accent-color: var(--accent); }

    /* Forms. */
    .ed-radio-form, .form-grid { gap: 6px 16px; }
    .form-grid .form-group { margin: 10px 0 0; font: 600 11px var(--font-sans); letter-spacing: 0.04em; color: var(--muted); }
    .form-row { gap: 2px; }
    .form-row label { font-size: 12px; font-weight: 500; }
    .form-row input[type="text"], .form-row input[type="number"], .form-row select, .editor-dialog input, .editor-dialog select, .rid input, .rid select, select {
        height: 24px; padding: 0 6px; font: 13px var(--font-sans); border-radius: 5px; background: var(--control); color: var(--text);
        border: 1px solid var(--control-border); box-shadow: var(--control-shadow);
    }
    .small { font-size: 11.5px; }
    .muted { color: var(--muted); }
    h2 { font-size: 15px; margin: 0 0 8px; }
    h3 { font-size: 13px; margin: 12px 0 6px; }

    /* Messages and dialogs. */
    .notice { padding: 6px 10px; border-radius: 6px; border-left-width: 3px; }
    .notice.bad { color: var(--text); }
    dialog.confirm, dialog.editor-dialog {
        padding: 18px 20px 16px; border: 0; border-radius: 12px; background: var(--surface); color: var(--text); box-shadow: var(--shadow);
    }
    dialog::backdrop { background: rgb(0 0 0 / 22%); }
    dialog h2 { font-size: 14px; font-weight: 700; margin: 0 0 8px; }
    dialog p { margin: 0 0 8px; }
    .confirm-actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 14px; }
    .progress { height: 6px; background: rgb(127 127 127 / 22%); }
    .progress > span { background: var(--accent); }
    .progress-stay { margin: 8px 0 0; }
    """#
}
