/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Settings;
import org.eclipse.jetty.ee8.servlet.ServletContextHandler;
import org.eclipse.jetty.ee8.servlet.ServletHolder;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.http.HttpBindManager;

import javax.servlet.http.HttpServlet;
import javax.servlet.http.HttpServletRequest;
import javax.servlet.http.HttpServletResponse;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * A challenge's web page, /captcha/ID on Openfire's port for web clients: ejabberd's page and script
 * (ejabberd/patches/ejabberd/06-captcha-pow-web.patch), for a client that cannot solve a proof of work. The browser finds
 * the answer, to be pasted into the client; a room's can be sent from the page. A picture's page (ID, and ID/image) has no script. Nothing in it is from elsewhere, the
 * policy allows its one script by its hash, and what a challenge puts into it is escaped.
 */
public final class Page extends HttpServlet {
    private static final String PATH = "/captcha";
    private static final String IMAGE = "/image";
    private static final int MAX_BODY = 2048;
    private static final String TEMPLATE = read("/captcha/page.html");
    private static final String SCRIPT = read("/captcha/pow.js");
    private static final String SCRIPT_HASH = Base64.getEncoder().encodeToString(Hashcash.sha256(SCRIPT.getBytes(StandardCharsets.UTF_8)));

    private final transient Challenges challenges;
    private transient ServletContextHandler context;

    public Page(Challenges challenges) {
        this.challenges = challenges;
    }

    void start() {
        context = new ServletContextHandler(null, PATH, ServletContextHandler.NO_SESSIONS);
        context.setClassLoader(getClass().getClassLoader());
        context.setMaxFormContentSize(MAX_BODY);
        context.addServlet(new ServletHolder(this), "/*");
        HttpBindManager.getInstance().addJettyHandler(context);
    }

    void stop() {
        if (context != null) {
            HttpBindManager.getInstance().removeJettyHandler(context);
            context = null;
        }
    }

    /** The address of the challenge ID's page; null when there is none to send anybody to. */
    public String url(String id) {
        if (context == null) {
            return null;
        }
        String base = Settings.text("captcha.url");
        if (base.isEmpty()) {
            if (!HttpBindManager.getInstance().isHttpsBindActive()) {
                return null;
            }
            base = "https://" + XMPPServer.getInstance().getServerInfo().getXMPPDomain() + ":"
                + HttpBindManager.HTTP_BIND_SECURE_PORT.getValue() + PATH;
        }
        return (base.endsWith("/") ? base : base + "/") + id;
    }

    /** What a form says first, for a client that shows it and can do no more. */
    public static String instruction(String url) {
        return "If your client cannot solve the proof of work, open " + url + " and enter the answer it shows.";
    }

    @Override
    protected void service(HttpServletRequest request, HttpServletResponse response) throws IOException {
        String path = request.getPathInfo();
        String id = path == null ? "" : path.substring(path.indexOf('/') + 1);
        switch (request.getMethod()) {
            case "GET", "HEAD" -> {
                boolean image = id.endsWith(IMAGE);
                Challenges.Open open = challenges.find(image ? id.substring(0, id.length() - IMAGE.length()) : id, Hashcash.now());
                if (image) {
                    if (open != null && open.challenge() instanceof Picture picture) {
                        send(response, 200, "image/png", picture.png());
                    } else {
                        send(response, 404, "<h1>404 Not Found</h1>", false);
                    }
                    return;
                }
                if (open == null) {
                    send(response, 404, "<h1>404 Not Found</h1>", false);
                } else {
                    send(response, 200, html(open), true);
                }
            }
            case "POST" -> {
                String counter = foreign(request.getHeader("Sec-Fetch-Site")) || request.getContentLengthLong() > MAX_BODY ? null : counter(request);
                switch (counter == null ? Challenges.Result.WRONG : challenges.page(id, counter, Hashcash.now())) {
                    case SOLVED -> send(response, 200, "<p>The CAPTCHA is valid.</p>", false);
                    case WRONG -> send(response, 401, "<h1>401 Unauthorized</h1>", false);
                    default -> send(response, 404, "<h1>404 Not Found</h1>", false);
                }
            }
            default -> {
                response.setHeader("Allow", "GET, HEAD, POST");
                send(response, 405, "<h1>405 Method Not Allowed</h1>", false);
            }
        }
    }

    /** Another site's page sent it. (Origin says nothing: this page sends no referrer, so a browser says null.) */
    static boolean foreign(String site) {
        return site != null && !site.equals("same-origin") && !site.equals("none");
    }

    /** The proof's counter, or a picture's text. */
    private static String counter(HttpServletRequest request) {
        try {
            String text = request.getParameter("key");
            return text != null ? text : request.getParameter("counter");
        } catch (RuntimeException e) {
            return null; // no form, or one too long
        }
    }

    static String html(Challenges.Open open) {
        boolean send = open.end() != null;
        if (!(open.challenge() instanceof Hashcash.Challenge proof)) {
            return picture(open.challenge().id(), send);
        }
        return TEMPLATE
            .replace("@HELP@", send ? "Enter the answer in the field your client shows for this challenge, or, if it shows none, send it from here."
                : "Enter the answer in the field your client shows for this challenge.")
            .replace("@SEND@", send ? "<input type='submit' id='pow-send' disabled='disabled' value='Send'/>" : "")
            .replace("@SCRIPT@", SCRIPT)
            .replace("@ID@", open.challenge().id())
            .replace("@LABEL@", proof.label())
            .replace("@PREFIX@", escape(open.challenge().prefix())); // the last: a nick is its owner's to choose
    }

    /** ejabberd's page of a picture; with SEND the answer can be sent from it. */
    private static String picture(String id, boolean send) {
        String picture = "<img src='" + id + IMAGE + "' alt=''/>";
        return "<!DOCTYPE html>\n<html lang='en'><head><meta http-equiv='Content-Type' content='text/html; charset=utf-8'/>"
            + "<meta name='viewport' content='width=device-width, initial-scale=1'/><title>CAPTCHA</title></head><body><div align='center'>"
            + (send ? "<form action='" + id + "' name='captcha' method='POST'>" + picture
                + "<br/>Enter the text you see<br/><input type='hidden' name='id' value='" + id + "'/>"
                + "<input type='text' name='key' size='10' autocomplete='off' autocapitalize='characters'/><br/>"
                + "<input type='submit' name='enter' value='OK'/></form>"
                : picture + "<p>Enter the text you see in the field your client shows for this challenge.</p>")
            + "</div></body></html>\n";
    }

    static String escape(String text) {
        StringBuilder out = new StringBuilder();
        for (char c : text.toCharArray()) {
            switch (c) {
                case '&' -> out.append("&amp;");
                case '<' -> out.append("&lt;");
                case '>' -> out.append("&gt;");
                case '"' -> out.append("&quot;");
                case '\'' -> out.append("&#39;");
                default -> out.append(c);
            }
        }
        return out.toString();
    }

    /** The scheme, host and port of the page, named beside 'self' as ejabberd does. */
    static String policy(String url) {
        String origin = "";
        if (url != null) {
            URI u = URI.create(url);
            origin = " " + u.getScheme() + "://" + u.getRawAuthority();
        }
        return "default-src 'none'; script-src 'sha256-" + SCRIPT_HASH + "'; style-src 'self' 'unsafe-inline'; img-src 'self'" + origin
            + "; form-action 'self'" + origin + "; base-uri 'none'; frame-ancestors 'none'";
    }

    private void send(HttpServletResponse response, int status, String html, boolean whole) throws IOException {
        byte[] body = (whole ? html : "<!DOCTYPE html>\n<html lang='en'><body>" + html + "</body></html>\n")
            .getBytes(StandardCharsets.UTF_8);
        send(response, status, "text/html; charset=utf-8", body);
    }

    private void send(HttpServletResponse response, int status, String type, byte[] body) throws IOException {
        response.setStatus(status);
        response.setContentType(type);
        response.setHeader("Content-Security-Policy", policy(url("")));
        response.setHeader("Cache-Control", "no-store");
        response.setHeader("Referrer-Policy", "no-referrer");
        response.setHeader("X-Content-Type-Options", "nosniff");
        response.setContentLength(body.length);
        response.getOutputStream().write(body);
    }

    private static String read(String resource) {
        try (InputStream in = Page.class.getResourceAsStream(resource)) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        } catch (IOException e) {
            throw new IllegalStateException(e);
        }
    }
}
