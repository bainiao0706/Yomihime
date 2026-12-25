package eu.kanade.tachiyomi.extension.zh.bilimangayomihime;

import android.app.Application;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.webkit.ValueCallback;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import androidx.preference.EditTextPreference;
import androidx.preference.ListPreference;
import androidx.preference.MultiSelectListPreference;
import androidx.preference.PreferenceScreen;
import androidx.preference.SwitchPreferenceCompat;
import eu.kanade.tachiyomi.source.ConfigurableSource;
import eu.kanade.tachiyomi.source.model.Filter;
import eu.kanade.tachiyomi.source.model.FilterList;
import eu.kanade.tachiyomi.source.model.MangasPage;
import eu.kanade.tachiyomi.source.model.Page;
import eu.kanade.tachiyomi.source.model.SChapter;
import eu.kanade.tachiyomi.source.model.SChapterImpl;
import eu.kanade.tachiyomi.source.model.SManga;
import eu.kanade.tachiyomi.source.model.SMangaImpl;
import eu.kanade.tachiyomi.source.online.HttpSource;
import java.io.IOException;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import okhttp3.Headers;
import okhttp3.Interceptor;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;
import org.jsoup.select.Elements;
import rx.Observable;
import uy.kohesive.injekt.InjektKt;

/**
 * Standalone Yomihime extension for https://www.bilimanga.net/
 *
 * Supports:
 * - Popular rankings (configurable ranking list)
 * - Latest updates
 * - Full category / region / year / status / anime / quality / award / update / tag filters
 * - Manga details with configurable extra info display
 * - Full chapter catalog grouped by volume
 * - Chapter page extraction via built-in AndroidCompat WebView/CEF so site scripts run naturally
 * - Custom User-Agent preference
 * - Conservative "reduce Cloudflare trigger" mode (consistent browser headers, gentle request pacing,
 *   and WebView cookie reuse; does NOT solve CAPTCHAs or bypass any challenge)
 */
public final class BilimangaYomihime extends HttpSource implements ConfigurableSource {

    public static final String BASE_URL = "https://www.bilimanga.net";
    public static final String DEFAULT_MOBILE_UA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) " +
            "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1";

    // Preference keys
    public static final String PREF_POPULAR_RANKING = "popular_ranking";
    public static final String PREF_MANGA_INFO_DISPLAY = "manga_info_display";
    public static final String PREF_CUSTOM_USER_AGENT = "custom_user_agent";
    public static final String PREF_REDUCE_CLOUDFLARE = "reduce_cloudflare";

    private static final String DEFAULT_POPULAR_RANKING = "weekvisit";
    private static final long CONSERVATIVE_MIN_INTERVAL_MS = 800L;
    private static final long WEBVIEW_TIMEOUT_MS = 25_000L;
    private static final long WEBVIEW_POLL_INTERVAL_MS = 500L;

    private static final String[] POPULAR_ENTRIES = new String[] {
        "周點擊榜",
        "月點擊榜",
        "周推薦榜",
        "月推薦榜",
        "周鮮花榜",
        "月鮮花榜",
        "總收藏榜",
        "新書熱榜",
        "最新入庫",
        "完結熱榜"
    };

    private static final String[] POPULAR_VALUES = new String[] {
        "weekvisit",
        "monthvisit",
        "weekvote",
        "monthvote",
        "weekflower",
        "monthflower",
        "goodnum",
        "newhot",
        "postdate",
        "completed_hot"
    };

    private static final String[] INFO_ENTRIES = new String[] {
        "作品別名",
        "作者與畫師",
        "連載狀態",
        "連載年份",
        "收藏數",
        "推薦數",
        "分類標籤",
        "最後更新日期"
    };

    private static final String[] INFO_VALUES = new String[] {
        "alt_title",
        "author",
        "status",
        "year",
        "fav",
        "vote",
        "tags",
        "updated"
    };

    private static final Set<String> DEFAULT_INFO_VALUES = Collections.unmodifiableSet(
        new HashSet<>(Arrays.asList("alt_title", "status", "year", "fav", "vote", "updated"))
    );

    private static final Pattern PAGE_NUM_PATTERN = Pattern.compile("_(\\d+)_\\d+_\\d+_\\d+\\.html");
    private static final Pattern TOP_PAGE_PATTERN = Pattern.compile("/(\\d+)\\.html");
    private static final Pattern CHAPTER_NUM_PATTERN = Pattern.compile("第\\s*([0-9０-９]+(?:\\.[0-9０-９]+)?)\\s*[話话章回]");
    private static final Pattern DETAIL_ID_PATTERN = Pattern.compile("/detail/(\\d+)\\.html");

    private final Object throttleLock = new Object();
    private long lastRequestAtMs = 0L;
    private volatile OkHttpClient cachedClient;

    @Override
    public String getName() {
        return "嗶哩漫畫 (Yomihime)";
    }

    @Override
    public String getBaseUrl() {
        return BASE_URL;
    }

    @Override
    public String getLang() {
        return "zh-Hant";
    }

    @Override
    public boolean getSupportsLatest() {
        return true;
    }

    @Override
    public int getVersionId() {
        return 1;
    }

    @Override
    public SharedPreferences getSourcePreferences() {
        return ConfigurableSource.super.getSourcePreferences();
    }

    private SharedPreferences safePrefs() {
        try {
            return getSourcePreferences();
        } catch (Throwable ignored) {
            return null;
        }
    }

    private String getEffectiveUserAgent() {
        SharedPreferences prefs = safePrefs();
        if (prefs != null) {
            String custom = prefs.getString(PREF_CUSTOM_USER_AGENT, "");
            if (custom != null && !custom.trim().isEmpty()) {
                return custom.trim();
            }
        }
        return DEFAULT_MOBILE_UA;
    }

    private boolean isReduceCloudflareEnabled() {
        SharedPreferences prefs = safePrefs();
        if (prefs == null) return true;
        return prefs.getBoolean(PREF_REDUCE_CLOUDFLARE, true);
    }

    private String getPopularRanking() {
        SharedPreferences prefs = safePrefs();
        if (prefs == null) return DEFAULT_POPULAR_RANKING;
        String value = prefs.getString(PREF_POPULAR_RANKING, DEFAULT_POPULAR_RANKING);
        if (value == null || value.trim().isEmpty()) return DEFAULT_POPULAR_RANKING;
        for (String allowed : POPULAR_VALUES) {
            if (allowed.equals(value)) return value;
        }
        return DEFAULT_POPULAR_RANKING;
    }

    private Set<String> getInfoDisplayPrefs() {
        SharedPreferences prefs = safePrefs();
        if (prefs == null) return DEFAULT_INFO_VALUES;
        Set<String> stored = prefs.getStringSet(PREF_MANGA_INFO_DISPLAY, DEFAULT_INFO_VALUES);
        return stored == null ? DEFAULT_INFO_VALUES : stored;
    }

    @Override
    protected Headers.Builder headersBuilder() {
        Headers.Builder builder = new Headers.Builder()
            .set("User-Agent", getEffectiveUserAgent())
            .set("Referer", BASE_URL + "/")
            .set("Accept-Language", "zh-TW,zh-Hant;q=0.9,zh-CN;q=0.8,zh;q=0.7,en;q=0.5");
        if (isReduceCloudflareEnabled()) {
            builder
                .set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8")
                .set("Upgrade-Insecure-Requests", "1");
        }
        return builder;
    }

    @Override
    public OkHttpClient getClient() {
        OkHttpClient local = cachedClient;
        if (local != null) return local;
        synchronized (this) {
            if (cachedClient == null) {
                cachedClient = getNetwork().getCloudflareClient().newBuilder()
                    .addInterceptor(new ConservativeHeaderInterceptor())
                    .build();
            }
            return cachedClient;
        }
    }

    private final class ConservativeHeaderInterceptor implements Interceptor {
        @Override
        public Response intercept(Chain chain) throws IOException {
            Request original = chain.request();
            String url = original.url().toString();
            boolean isImage = isImageRequestUrl(url, original.header("Accept"));

            if (isReduceCloudflareEnabled() && !isImage) {
                applyGentleThrottle();
            }

            Request.Builder builder = original.newBuilder();
            String configuredUa = getEffectiveUserAgent();
            if (original.header("User-Agent") == null || original.header("User-Agent").trim().isEmpty()) {
                builder.header("User-Agent", configuredUa);
            }
            if (original.header("Referer") == null) {
                builder.header("Referer", BASE_URL + "/");
            }
            if (isReduceCloudflareEnabled()) {
                if (original.header("Accept-Language") == null) {
                    builder.header("Accept-Language", "zh-TW,zh-Hant;q=0.9,zh-CN;q=0.8,zh;q=0.7,en;q=0.5");
                }
                if (isImage) {
                    if (original.header("Sec-Fetch-Dest") == null) {
                        builder.header("Sec-Fetch-Dest", "image");
                    }
                    if (original.header("Sec-Fetch-Mode") == null) {
                        builder.header("Sec-Fetch-Mode", "no-cors");
                    }
                    if (original.header("Sec-Fetch-Site") == null) {
                        builder.header("Sec-Fetch-Site", "same-site");
                    }
                } else {
                    if (original.header("Accept") == null) {
                        builder.header("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8");
                    }
                    if (original.header("Sec-Fetch-Dest") == null) {
                        builder.header("Sec-Fetch-Dest", "document");
                    }
                    if (original.header("Sec-Fetch-Mode") == null) {
                        builder.header("Sec-Fetch-Mode", "navigate");
                    }
                    if (original.header("Sec-Fetch-Site") == null) {
                        builder.header("Sec-Fetch-Site", "same-origin");
                    }
                    if (original.header("Upgrade-Insecure-Requests") == null) {
                        builder.header("Upgrade-Insecure-Requests", "1");
                    }
                }
            }
            return chain.proceed(builder.build());
        }
    }

    private void applyGentleThrottle() {
        synchronized (throttleLock) {
            long now = System.currentTimeMillis();
            long elapsed = now - lastRequestAtMs;
            if (elapsed < CONSERVATIVE_MIN_INTERVAL_MS && lastRequestAtMs > 0L) {
                try {
                    Thread.sleep(CONSERVATIVE_MIN_INTERVAL_MS - elapsed);
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                }
            }
            lastRequestAtMs = System.currentTimeMillis();
        }
    }

    private static boolean isImageRequestUrl(String url, String acceptHeader) {
        if (acceptHeader != null && acceptHeader.toLowerCase(Locale.ROOT).contains("image/")) {
            return true;
        }
        String lower = url.toLowerCase(Locale.ROOT);
        int q = lower.indexOf('?');
        String path = q >= 0 ? lower.substring(0, q) : lower;
        return path.endsWith(".avif") || path.endsWith(".webp") || path.endsWith(".jpg") ||
            path.endsWith(".jpeg") || path.endsWith(".png") || path.endsWith(".gif");
    }

    private Request buildGet(String url) {
        return new Request.Builder()
            .url(url)
            .headers(headersBuilder().build())
            .get()
            .build();
    }

    private static String readResponseBody(Response response) {
        try {
            if (response.body() == null) return "";
            return response.body().string();
        } catch (IOException e) {
            throw new RuntimeException("讀取回應失敗: " + e.getMessage(), e);
        }
    }

    private static boolean isVerificationPage(String html) {
        if (html == null || html.isEmpty()) return false;
        String lower = html.toLowerCase(Locale.ROOT);
        return lower.contains("cf-browser-verification") ||
            lower.contains("cf-challenge") ||
            lower.contains("challenges.cloudflare.com") ||
            lower.contains("turnstile") ||
            lower.contains("just a moment...") ||
            html.contains("輸入驗證碼") ||
            html.contains("输入验证码") ||
            html.contains("驗證碼錯誤") ||
            html.contains("checkcode.php") ||
            (lower.contains("captcha") && html.length() < 12000) ||
            (html.contains("安全驗證") && html.length() < 12000);
    }

    // -------------------------------------------------------------------------
    // Popular / Latest / Search & Filters
    // -------------------------------------------------------------------------

    @Override
    protected Request popularMangaRequest(int page) {
        int safePage = Math.max(1, page);
        String ranking = getPopularRanking();
        String url;
        if ("completed_hot".equals(ranking)) {
            url = BASE_URL + "/topfull/weekvisit/" + safePage + ".html";
        } else {
            url = BASE_URL + "/top/" + ranking + "/" + safePage + ".html";
        }
        return buildGet(url);
    }

    @Override
    protected MangasPage popularMangaParse(Response response) {
        String html = readResponseBody(response);
        if (isVerificationPage(html)) {
            throw new IllegalStateException("嗶哩漫畫要求人工驗證（Cloudflare/驗證碼），請在內置 WebView 中手動完成驗證後重試。");
        }
        return parseMangaList(html, response.request().url().toString(), true);
    }

    @Override
    protected Request latestUpdatesRequest(int page) {
        int safePage = Math.max(1, page);
        String url = BASE_URL + "/filter/lastupdate_0_0_0_0_0_0_0_" + safePage + "_0_0_0.html";
        return buildGet(url);
    }

    @Override
    protected MangasPage latestUpdatesParse(Response response) {
        String html = readResponseBody(response);
        if (isVerificationPage(html)) {
            throw new IllegalStateException("嗶哩漫畫要求人工驗證（Cloudflare/驗證碼），請在內置 WebView 中手動完成驗證後重試。");
        }
        return parseMangaList(html, response.request().url().toString(), false);
    }

    @Override
    protected Request searchMangaRequest(int page, String query, FilterList filters) {
        int safePage = Math.max(1, page);
        String trimmedQuery = query == null ? "" : query.trim();
        if (!trimmedQuery.isEmpty()) {
            String encoded = URLEncoder.encode(trimmedQuery, StandardCharsets.UTF_8);
            String url = BASE_URL + "/search.html?searchkey=" + encoded +
                (safePage > 1 ? "&page=" + safePage : "");
            return buildGet(url);
        }

        String order = "lastupdate";
        String sortid = "0";
        String rgroupid = "0";
        String pubtime = "0";
        String isfull = "0";
        String anime = "0";
        String quality = "0";
        String update = "0";
        String inmatch = "0";
        List<String> tagIds = new ArrayList<>();

        if (filters != null) {
            for (Filter<?> f : filters) {
                if (f instanceof OrderFilter) {
                    order = ((OrderFilter) f).selectedValue();
                } else if (f instanceof CategoryFilter) {
                    sortid = ((CategoryFilter) f).selectedValue();
                } else if (f instanceof RegionFilter) {
                    rgroupid = ((RegionFilter) f).selectedValue();
                } else if (f instanceof YearFilter) {
                    pubtime = ((YearFilter) f).selectedValue();
                } else if (f instanceof StatusFilter) {
                    isfull = ((StatusFilter) f).selectedValue();
                } else if (f instanceof AnimeFilter) {
                    anime = ((AnimeFilter) f).selectedValue();
                } else if (f instanceof QualityFilter) {
                    quality = ((QualityFilter) f).selectedValue();
                } else if (f instanceof UpdateFilter) {
                    update = ((UpdateFilter) f).selectedValue();
                } else if (f instanceof AwardFilter) {
                    inmatch = ((AwardFilter) f).selectedValue();
                } else if (f instanceof TagGroup) {
                    for (TagCheckBox box : ((TagGroup) f).getState()) {
                        if (Boolean.TRUE.equals(box.getState()) && tagIds.size() < 4) {
                            tagIds.add(box.tagValue);
                        }
                    }
                }
            }
        }

        String tagid = tagIds.isEmpty() ? "0" : String.join("-", tagIds);
        String url = BASE_URL + "/filter/" +
            order + "_" + tagid + "_" + isfull + "_" + anime + "_" +
            rgroupid + "_" + sortid + "_" + update + "_" + quality + "_" +
            safePage + "_0_" + pubtime + "_" + inmatch + ".html";
        return buildGet(url);
    }

    @Override
    protected MangasPage searchMangaParse(Response response) {
        String html = readResponseBody(response);
        if (isVerificationPage(html)) {
            throw new IllegalStateException(
                "嗶哩漫畫搜尋頁面需要人工完成驗證碼/安全驗證。本插件不會自動識別或繞過驗證碼；" +
                    "請先在內置 WebView 打開站點手動完成驗證，或改用「篩選」分類瀏覽。"
            );
        }
        return parseMangaList(html, response.request().url().toString(), false);
    }

    private MangasPage parseMangaList(String html, String baseUrl, boolean isTopPage) {
        Document doc = Jsoup.parse(html, baseUrl);
        List<SManga> mangas = new ArrayList<>();
        Set<String> seenUrls = new HashSet<>();

        Elements items = doc.select("li.book-li > a.book-layout[href*=/detail/]");
        if (items.isEmpty()) {
            items = doc.select("a.book-layout[href*=/detail/]");
        }

        for (Element item : items) {
            String href = item.attr("abs:href");
            if (href.isEmpty()) {
                href = absoluteUrl(item.attr("href"));
            }
            String relUrl = normalizeMangaUrl(href);
            if (relUrl.isEmpty() || !seenUrls.add(relUrl)) continue;

            Element titleEl = item.selectFirst("h4.book-title");
            if (titleEl == null) titleEl = item.selectFirst(".book-title");
            String title = titleEl != null ? titleEl.text().trim() : "";
            if (title.isEmpty()) continue;

            Element imgEl = item.selectFirst("img");
            String thumb = extractImageUrl(imgEl);

            Element authorEl = item.selectFirst(".book-author");
            String author = authorEl != null ? cleanAuthorText(authorEl.text()) : "";

            SMangaImpl manga = new SMangaImpl();
            manga.setUrl(relUrl);
            manga.setTitle(title);
            if (!thumb.isEmpty()) {
                manga.setThumbnail_url(thumb);
            }
            if (!author.isEmpty()) {
                manga.setAuthor(author);
            }
            mangas.add(manga);
        }

        boolean hasNext = detectHasNextPage(doc, baseUrl, isTopPage, mangas.size());
        return new MangasPage(mangas, hasNext);
    }

    private static boolean detectHasNextPage(Document doc, String currentUrl, boolean isTopPage, int itemCount) {
        if (itemCount <= 0) return false;
        Element pageLink = doc.selectFirst("#pagelink, .pagelink");
        if (pageLink == null) {
            // Bilimanga ranking pages (/top/{type}/{page}.html) omit #pagelink but paginate in chunks of 50.
            return isTopPage && itemCount >= 50;
        }

        int currentPage = 1;
        Element strong = pageLink.selectFirst("strong");
        if (strong != null) {
            Integer parsed = tryParseInt(strong.text().trim());
            if (parsed != null && parsed > 0) currentPage = parsed;
        } else {
            Matcher m = (isTopPage ? TOP_PAGE_PATTERN : PAGE_NUM_PATTERN).matcher(currentUrl);
            if (m.find()) {
                Integer parsed = tryParseInt(m.group(1));
                if (parsed != null && parsed > 0) currentPage = parsed;
            }
        }

        int maxPage = currentPage;
        for (Element a : pageLink.select("a[href]")) {
            Integer num = tryParseInt(a.text().trim());
            if (num != null && num > maxPage) {
                maxPage = num;
            }
            String href = a.attr("href");
            Matcher m = (isTopPage ? TOP_PAGE_PATTERN : PAGE_NUM_PATTERN).matcher(href);
            if (m.find()) {
                Integer hrefNum = tryParseInt(m.group(1));
                if (hrefNum != null && hrefNum > maxPage) {
                    maxPage = hrefNum;
                }
            }
        }
        if (maxPage > currentPage) return true;
        return pageLink.selectFirst("a.next") != null;
    }

    // -------------------------------------------------------------------------
    // Manga Details
    // -------------------------------------------------------------------------

    @Override
    public Request mangaDetailsRequest(SManga manga) {
        return buildGet(absoluteUrl(manga.getUrl()));
    }

    @Override
    protected SManga mangaDetailsParse(Response response) {
        String html = readResponseBody(response);
        if (isVerificationPage(html)) {
            throw new IllegalStateException("嗶哩漫畫要求人工驗證（Cloudflare/驗證碼），請在內置 WebView 中手動完成驗證後重試。");
        }
        String pageUrl = response.request().url().toString();
        Document doc = Jsoup.parse(html, pageUrl);

        SMangaImpl manga = new SMangaImpl();
        manga.setUrl(normalizeMangaUrl(pageUrl));

        Element titleEl = doc.selectFirst("h1.book-title");
        if (titleEl != null) {
            manga.setTitle(titleEl.text().trim());
        }

        Element coverEl = doc.selectFirst(".module-book-cover img.book-cover, img.book-cover");
        String thumb = extractImageUrl(coverEl);
        if (!thumb.isEmpty()) {
            manga.setThumbnail_url(thumb);
        }

        List<String> authors = new ArrayList<>();
        for (Element el : doc.select(".authorname a")) {
            String name = el.text().trim();
            if (!name.isEmpty() && !authors.contains(name)) authors.add(name);
        }
        List<String> artists = new ArrayList<>();
        for (Element el : doc.select(".illname a")) {
            String name = el.text().trim();
            if (!name.isEmpty() && !artists.contains(name)) artists.add(name);
        }
        if (!authors.isEmpty()) {
            manga.setAuthor(String.join(", ", authors));
        }
        if (!artists.isEmpty()) {
            manga.setArtist(String.join(", ", artists));
        } else if (!authors.isEmpty()) {
            manga.setArtist(String.join(", ", authors));
        }

        String altTitle = "";
        Element backupEl = doc.selectFirst(".backupname");
        if (backupEl != null) {
            altTitle = backupEl.text().trim();
        }

        String statusText = "";
        String yearText = "";
        String favText = "";
        String voteText = "";
        int status = SManga.UNKNOWN;
        for (Element em : doc.select("p.book-meta.book-layout-inline em")) {
            String t = em.text().trim();
            if (t.contains("連載中") || t.contains("连载中")) {
                status = SManga.ONGOING;
                statusText = t;
            } else if (t.contains("已完結") || t.contains("已完结") || t.contains("完結")) {
                status = SManga.COMPLETED;
                statusText = t;
            } else if (t.contains("連載於") || t.contains("连载于") || t.endsWith("年")) {
                yearText = t;
            } else if (t.contains("收藏")) {
                favText = t;
            } else if (t.contains("推薦") || t.contains("推荐")) {
                voteText = t;
            }
        }
        manga.setStatus(status);

        List<String> tags = new ArrayList<>();
        for (Element a : doc.select(".tag-small-group a")) {
            String t = a.text().trim();
            if (!t.isEmpty() && !tags.contains(t)) tags.add(t);
        }
        if (!tags.isEmpty()) {
            manga.setGenre(String.join(", ", tags));
        }

        String updatedText = "";
        Element updatedEl = doc.selectFirst(".book-status .book-meta-l");
        if (updatedEl != null) {
            updatedText = updatedEl.text().replace("最後更新", "").replace("·", "").trim();
        }

        String summary = "";
        Element summaryEl = doc.selectFirst("section.book-summary content, #bookSummary content");
        if (summaryEl != null) {
            String rawHtml = summaryEl.html();
            summary = restoreLineBreaks(rawHtml);
        }

        Set<String> showInfo = getInfoDisplayPrefs();
        StringBuilder desc = new StringBuilder();
        if (showInfo.contains("alt_title") && !altTitle.isEmpty()) {
            desc.append("別名：").append(altTitle).append('\n');
        }
        if (showInfo.contains("author") && (!authors.isEmpty() || !artists.isEmpty())) {
            StringBuilder line = new StringBuilder();
            if (!authors.isEmpty()) line.append("作者：").append(String.join(", ", authors));
            if (!artists.isEmpty()) {
                if (line.length() > 0) line.append(" ｜ ");
                line.append("畫師：").append(String.join(", ", artists));
            }
            desc.append(line).append('\n');
        }
        List<String> metaParts = new ArrayList<>();
        if (showInfo.contains("status") && !statusText.isEmpty()) metaParts.add(statusText);
        if (showInfo.contains("year") && !yearText.isEmpty()) metaParts.add(yearText);
        if (showInfo.contains("fav") && !favText.isEmpty()) metaParts.add(favText);
        if (showInfo.contains("vote") && !voteText.isEmpty()) metaParts.add(voteText);
        if (!metaParts.isEmpty()) {
            desc.append(String.join(" · ", metaParts)).append('\n');
        }
        if (showInfo.contains("updated") && !updatedText.isEmpty()) {
            desc.append("最後更新：").append(updatedText).append('\n');
        }
        if (showInfo.contains("tags") && !tags.isEmpty()) {
            desc.append("標籤：").append(String.join(" / ", tags)).append('\n');
        }
        if (!summary.isEmpty()) {
            if (desc.length() > 0) desc.append('\n');
            desc.append(summary);
        }

        manga.setDescription(desc.toString().trim());
        manga.setInitialized(true);
        return manga;
    }

    // -------------------------------------------------------------------------
    // Chapter List
    // -------------------------------------------------------------------------

    @Override
    protected Request chapterListRequest(SManga manga) {
        String url = absoluteUrl(manga.getUrl());
        Matcher m = DETAIL_ID_PATTERN.matcher(url);
        if (m.find()) {
            return buildGet(BASE_URL + "/read/" + m.group(1) + "/catalog");
        }
        if (url.endsWith("/catalog")) {
            return buildGet(url);
        }
        return buildGet(url);
    }

    @Override
    protected List<SChapter> chapterListParse(Response response) {
        String html = readResponseBody(response);
        if (isVerificationPage(html)) {
            throw new IllegalStateException("嗶哩漫畫要求人工驗證（Cloudflare/驗證碼），請在內置 WebView 中手動完成驗證後重試。");
        }
        String pageUrl = response.request().url().toString();
        Document doc = Jsoup.parse(html, pageUrl);

        List<SChapter> chapters = new ArrayList<>();
        Set<String> seenUrls = new LinkedHashSet<>();

        Elements volumeBlocks = doc.select(".catalog-volume");
        if (!volumeBlocks.isEmpty()) {
            for (Element vol : volumeBlocks) {
                Element volTitleEl = vol.selectFirst(".chapter-bar h3");
                String volTitle = volTitleEl != null ? volTitleEl.text().trim() : "";
                Elements links = vol.select("ul.volume-chapters li.chapter-li a.chapter-li-a[href*=/read/]");
                appendChapters(chapters, seenUrls, links, volTitle);
            }
        } else {
            Elements links = doc.select("ul.volume-chapters li.chapter-li a.chapter-li-a[href*=/read/]");
            if (links.isEmpty()) {
                links = doc.select("a.chapter-li-a[href*=/read/]");
            }
            appendChapters(chapters, seenUrls, links, "");
        }

        Collections.reverse(chapters);
        return chapters;
    }

    private static void appendChapters(
        List<SChapter> out,
        Set<String> seenUrls,
        Elements links,
        String volumeName
    ) {
        for (Element link : links) {
            String href = link.attr("href").trim();
            if (href.isEmpty() || href.contains("/catalog") || href.startsWith("javascript:")) continue;
            String relUrl = normalizePath(href);
            if (!seenUrls.add(relUrl)) continue;

            Element nameEl = link.selectFirst(".chapter-index");
            String name = nameEl != null ? nameEl.text().trim() : link.text().trim();
            if (name.isEmpty()) name = relUrl;

            SChapterImpl ch = new SChapterImpl();
            ch.setUrl(relUrl);
            ch.setName(name);
            if (!volumeName.isEmpty()) {
                ch.setVolume(volumeName);
            }
            ch.setChapter_number(parseChapterNumber(name, out.size() + 1));
            out.add(ch);
        }
    }

    private static float parseChapterNumber(String name, int fallback) {
        String normalized = toAsciiDigits(name);
        Matcher m = CHAPTER_NUM_PATTERN.matcher(normalized);
        if (m.find()) {
            try {
                return Float.parseFloat(m.group(1));
            } catch (NumberFormatException ignored) {
            }
        }
        return (float) fallback;
    }

    // -------------------------------------------------------------------------
    // Page List (via built-in AndroidCompat WebView / CEF)
    // -------------------------------------------------------------------------

    @Override
    public Observable<List<Page>> fetchPageList(final SChapter chapter) {
        return Observable.fromCallable(() -> extractPagesViaWebView(chapter));
    }

    @Override
    protected List<Page> pageListParse(Response response) {
        throw new UnsupportedOperationException("Pages are extracted through WebView/CEF");
    }

    private List<Page> extractPagesViaWebView(SChapter chapter) {
        final String chapterUrl = absoluteUrl(chapter.getUrl());
        final String mobileUa = getEffectiveUserAgent();

        final Application app;
        try {
            app = InjektKt.getInjekt().getInstance(Application.class);
        } catch (Throwable t) {
            throw new IllegalStateException("無法取得 Application Context 以初始化 WebView: " + t.getMessage(), t);
        }

        final Handler mainHandler = new Handler(Looper.getMainLooper());
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicReference<List<String>> urlsRef = new AtomicReference<>(Collections.emptyList());
        final AtomicReference<String> errorRef = new AtomicReference<>(null);
        final AtomicBoolean finished = new AtomicBoolean(false);
        final AtomicBoolean pageFinishedOnce = new AtomicBoolean(false);
        final AtomicInteger polls = new AtomicInteger(0);
        final AtomicReference<WebView> webViewRef = new AtomicReference<>(null);
        final long startMs = System.currentTimeMillis();

        final String extractJs = buildExtractImagesJs();

        mainHandler.post(() -> {
            final WebView webView;
            try {
                webView = new WebView(app);
                webViewRef.set(webView);
            } catch (Throwable t) {
                errorRef.set("初始化內置 WebView 失敗: " + t.getMessage());
                finished.set(true);
                latch.countDown();
                return;
            }

            final WebSettings settings = webView.getSettings();
            settings.setJavaScriptEnabled(true);
            settings.setDomStorageEnabled(true);
            settings.setDatabaseEnabled(true);
            settings.setUserAgentString(mobileUa);

            final Runnable[] pollHolder = new Runnable[1];
            pollHolder[0] = () -> {
                if (finished.get()) return;
                if (System.currentTimeMillis() - startMs > WEBVIEW_TIMEOUT_MS) {
                    errorRef.set("載入章節頁面超時（25 秒）。若站點觸發驗證，請在內置 WebView 手動完成驗證後重試。");
                    finished.set(true);
                    latch.countDown();
                    return;
                }
                final int attempt = polls.incrementAndGet();
                webView.evaluateJavascript(extractJs, (ValueCallback<String>) rawResult -> {
                    if (finished.get()) return;
                    String payload = unwrapJsString(rawResult);
                    if (payload != null && payload.startsWith("ERR:")) {
                        errorRef.set(payload.substring(4).trim());
                        finished.set(true);
                        latch.countDown();
                        return;
                    }
                    if (payload != null && payload.startsWith("OK:")) {
                        List<String> extracted = parseUrlLines(payload.substring(3));
                        if (!extracted.isEmpty()) {
                            urlsRef.set(extracted);
                            finished.set(true);
                            latch.countDown();
                            return;
                        }
                    }
                    if (attempt < 50 && !finished.get()) {
                        mainHandler.postDelayed(pollHolder[0], WEBVIEW_POLL_INTERVAL_MS);
                    } else if (!finished.get()) {
                        errorRef.set("未能從章節頁面擷取圖片，請檢查網絡或先在內置 WebView 打開該章節確認。");
                        finished.set(true);
                        latch.countDown();
                    }
                });
            };

            webView.setWebViewClient(new WebViewClient() {
                @Override
                public void onPageFinished(WebView view, String url) {
                    if (pageFinishedOnce.compareAndSet(false, true) && !finished.get()) {
                        mainHandler.postDelayed(pollHolder[0], 600L);
                    }
                }

                @Override
                public void onReceivedError(WebView view, int errorCode, String description, String failingUrl) {
                    if (failingUrl != null && failingUrl.equals(chapterUrl) && !finished.get()) {
                        errorRef.set("章節頁面載入錯誤 (" + errorCode + "): " + description);
                        finished.set(true);
                        latch.countDown();
                    }
                }
            });

            webView.loadUrl(chapterUrl);
            mainHandler.postDelayed(() -> {
                if (!pageFinishedOnce.get() && !finished.get()) {
                    pollHolder[0].run();
                }
            }, 1500L);
        });

        try {
            boolean done = latch.await(WEBVIEW_TIMEOUT_MS + 5_000L, TimeUnit.MILLISECONDS);
            if (!done && !finished.get()) {
                errorRef.set("等待 WebView 回應超時。");
            }
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("載入章節頁面已中斷");
        } finally {
            finished.set(true);
            final WebView toDestroy = webViewRef.getAndSet(null);
            if (toDestroy != null) {
                mainHandler.post(() -> {
                    try {
                        toDestroy.stopLoading();
                        toDestroy.destroy();
                    } catch (Throwable ignored) {
                    }
                });
            }
        }

        String err = errorRef.get();
        if (err != null && !err.isEmpty()) {
            throw new IllegalStateException(err);
        }

        List<String> urls = urlsRef.get();
        if (urls == null || urls.isEmpty()) {
            throw new IllegalStateException("章節未返回任何圖片 URL");
        }

        List<Page> pages = new ArrayList<>(urls.size());
        for (int i = 0; i < urls.size(); i++) {
            pages.add(new Page(i, chapterUrl, urls.get(i), null));
        }
        return pages;
    }

    private static String buildExtractImagesJs() {
        // Note: psdkimr3.js unscrambles img.imagecontent order and inserts decoy clones hidden via CSS.
        // We wait for readyState==='complete' and read visible images in live DOM order.
        return "(function(){" +
            "try{" +
            "var text=(document.body&&document.body.innerText)||'';" +
            "if(text.indexOf('不支持桌面電腦端瀏覽器')>=0||text.indexOf('不支持桌面电脑端浏览器')>=0){" +
            "return 'ERR:站點提示目前為桌面端 UA，無法顯示章節內容。請在插件設置中填入移動端 User-Agent，或關閉全局「強制覆蓋插件自帶 UA」。';}" +
            "var html=(document.documentElement&&document.documentElement.innerHTML)||'';" +
            "if(html.indexOf('cf-challenge')>=0||html.indexOf('challenges.cloudflare.com')>=0||text.indexOf('Just a moment')>=0||html.indexOf('checkcode.php')>=0){" +
            "return 'ERR:站點要求人工完成 Cloudflare/驗證碼驗證，請先在內置 WebView 中手動打開並完成驗證後重試。';}" +
            "var container=document.querySelector('#acontentz');" +
            "if(!container){return 'WAIT:NO_CONTAINER';}" +
            "var imgs=container.querySelectorAll('img.imagecontent, img[data-src], img[src]');" +
            "if(!imgs||imgs.length===0){return 'WAIT:NO_IMGS';}" +
            "if(document.readyState!=='complete'){return 'WAIT:LOADING';}" +
            "var out=[];var seen={};" +
            "for(var i=0;i<imgs.length;i++){" +
            "var im=imgs[i];" +
            "var cs=window.getComputedStyle(im);" +
            "if(cs&&(cs.display==='none'||cs.visibility==='hidden'||parseFloat(cs.opacity)===0)){continue;}" +
            "var u=im.getAttribute('data-src')||im.getAttribute('data-original')||im.getAttribute('src')||'';" +
            "u=u.trim();" +
            "if(!u||u.indexOf('data:')===0||u.indexOf('book-cover-no')>=0||u.indexOf('ok.avif')>=0||u.indexOf('loading')>=0){continue;}" +
            "if(u.indexOf('//')===0){u='https:'+u;}" +
            "else if(u.indexOf('/')===0){u=location.origin+u;}" +
            "if(seen[u]){continue;}" +
            "seen[u]=1;out.push(u);" +
            "}" +
            "if(out.length===0){return 'WAIT:EMPTY';}" +
            "return 'OK:'+out.join('\\n');" +
            "}catch(e){return 'ERR:JS 擷取異常: '+(e&&e.message?e.message:String(e));}" +
            "})();";
    }

    static String unwrapJsString(String raw) {
        if (raw == null || "null".equals(raw)) return null;
        String s = raw.trim();
        if (s.length() >= 2 && s.charAt(0) == '"' && s.charAt(s.length() - 1) == '"') {
            StringBuilder out = new StringBuilder(s.length());
            for (int i = 1; i < s.length() - 1; i++) {
                char c = s.charAt(i);
                if (c == '\\' && i + 1 < s.length() - 1) {
                    char next = s.charAt(++i);
                    switch (next) {
                        case 'n': out.append('\n'); break;
                        case 'r': out.append('\r'); break;
                        case 't': out.append('\t'); break;
                        case '\\': out.append('\\'); break;
                        case '"': out.append('"'); break;
                        case '/': out.append('/'); break;
                        case 'u':
                            if (i + 4 < s.length() - 1) {
                                String hex = s.substring(i + 1, i + 5);
                                try {
                                    out.append((char) Integer.parseInt(hex, 16));
                                    i += 4;
                                } catch (NumberFormatException ignored) {
                                    out.append("\\u").append(hex);
                                    i += 4;
                                }
                            }
                            break;
                        default:
                            out.append(next);
                            break;
                    }
                } else {
                    out.append(c);
                }
            }
            return out.toString();
        }
        return s;
    }

    static List<String> parseUrlLines(String body) {
        List<String> out = new ArrayList<>();
        if (body == null || body.isEmpty()) return out;
        String[] lines = body.split("\\r?\\n");
        for (String line : lines) {
            String trimmed = line.trim();
            if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
                out.add(trimmed);
            }
        }
        return out;
    }

    @Override
    protected Request imageRequest(Page page) {
        String referer = page.getUrl();
        if (referer == null || referer.isEmpty()) {
            referer = BASE_URL + "/";
        } else if (!referer.startsWith("http")) {
            referer = absoluteUrl(referer);
        }
        String imageUrl = page.getImageUrl();
        if (imageUrl == null || imageUrl.isEmpty()) {
            throw new IllegalStateException("圖片地址為空 (index=" + page.getIndex() + ")");
        }
        Headers.Builder hb = new Headers.Builder()
            .set("User-Agent", getEffectiveUserAgent())
            .set("Referer", referer)
            .set("Accept", "image/webp,image/png,image/jpeg,image/*;q=0.8")
            .set("Accept-Language", "zh-TW,zh-Hant;q=0.9,zh-CN;q=0.8,zh;q=0.7,en;q=0.5");
        return new Request.Builder()
            .url(imageUrl)
            .headers(hb.build())
            .get()
            .build();
    }

    // -------------------------------------------------------------------------
    // Preferences
    // -------------------------------------------------------------------------

    @Override
    public void setupPreferenceScreen(PreferenceScreen screen) {
        // 1. Popular ranking content
        ListPreference popularPref = new ListPreference(screen.getContext());
        popularPref.setKey(PREF_POPULAR_RANKING);
        popularPref.setTitle("熱門漫畫顯示內容");
        popularPref.setSummary("選擇「熱門」頁面顯示的排行榜");
        popularPref.setEntries(POPULAR_ENTRIES);
        popularPref.setEntryValues(POPULAR_VALUES);
        popularPref.setDefaultValue(DEFAULT_POPULAR_RANKING);
        screen.addPreference(popularPref);

        // 2. Manga info display preferences
        MultiSelectListPreference infoPref = new MultiSelectListPreference(screen.getContext());
        infoPref.setKey(PREF_MANGA_INFO_DISPLAY);
        infoPref.setTitle("作品信息顯示偏好");
        infoPref.setSummary("設定作品簡介中需要顯示的額外信息");
        infoPref.setEntries(INFO_ENTRIES);
        infoPref.setEntryValues(INFO_VALUES);
        infoPref.setDefaultValue(DEFAULT_INFO_VALUES);
        screen.addPreference(infoPref);

        // 3. Custom User-Agent
        EditTextPreference uaPref = new EditTextPreference(screen.getContext());
        uaPref.setKey(PREF_CUSTOM_USER_AGENT);
        uaPref.setTitle("自定义 User-Agent");
        uaPref.setSummary("留空则使用默认移动端 Safari UA；哔哩漫画章节页需要移动端 UA");
        uaPref.setDialogTitle("自定义 User-Agent");
        uaPref.setDialogMessage("留空将恢复默认 iPhone Safari UA。");
        uaPref.setDefaultValue("");
        screen.addPreference(uaPref);

        // 4. Conservative "Reduce Cloudflare trigger" toggle
        SwitchPreferenceCompat cfPref = new SwitchPreferenceCompat(screen.getContext());
        cfPref.setKey(PREF_REDUCE_CLOUDFLARE);
        cfPref.setTitle("降低 Cloudflare 触发");
        cfPref.setSummary("保守模式：补全一致的浏览器请求头、启用 800ms 温和请求间隔并复用 WebView Cookie（不绕过验证）");
        cfPref.setDefaultValue(true);
        screen.addPreference(cfPref);
    }

    // -------------------------------------------------------------------------
    // Filters (from https://www.bilimanga.net/filter/)
    // -------------------------------------------------------------------------

    @Override
    public FilterList getFilterList() {
        List<TagCheckBox> tags = Arrays.asList(
            new TagCheckBox("奇幻", "1"),
            new TagCheckBox("冒險", "2"),
            new TagCheckBox("異世界", "3"),
            new TagCheckBox("龍傲天", "4"),
            new TagCheckBox("魔法", "5"),
            new TagCheckBox("仙俠", "6"),
            new TagCheckBox("戰爭", "7"),
            new TagCheckBox("熱血", "8"),
            new TagCheckBox("戰鬥", "9"),
            new TagCheckBox("競技", "10"),
            new TagCheckBox("懸疑", "11"),
            new TagCheckBox("驚悚", "12"),
            new TagCheckBox("獵奇", "13"),
            new TagCheckBox("神鬼", "14"),
            new TagCheckBox("偵探", "15"),
            new TagCheckBox("校園", "16"),
            new TagCheckBox("日常", "17"),
            new TagCheckBox("JK", "18"),
            new TagCheckBox("JC", "19"),
            new TagCheckBox("青梅竹馬", "20"),
            new TagCheckBox("妹妹", "21"),
            new TagCheckBox("大小姐", "22"),
            new TagCheckBox("女兒", "23"),
            new TagCheckBox("戀愛", "24"),
            new TagCheckBox("耽美", "25"),
            new TagCheckBox("百合", "26"),
            new TagCheckBox("NTR", "27"),
            new TagCheckBox("後宮", "28"),
            new TagCheckBox("職場", "29"),
            new TagCheckBox("經營", "30"),
            new TagCheckBox("犯罪", "31"),
            new TagCheckBox("旅行", "32"),
            new TagCheckBox("群像", "33"),
            new TagCheckBox("女性視角", "34"),
            new TagCheckBox("歷史", "35"),
            new TagCheckBox("武俠", "36"),
            new TagCheckBox("東方", "37"),
            new TagCheckBox("勵志", "38"),
            new TagCheckBox("宅系", "39"),
            new TagCheckBox("科幻", "40"),
            new TagCheckBox("機戰", "41"),
            new TagCheckBox("遊戲", "42"),
            new TagCheckBox("異能", "43"),
            new TagCheckBox("腦洞", "44"),
            new TagCheckBox("病嬌", "45"),
            new TagCheckBox("人外", "46"),
            new TagCheckBox("復仇", "47"),
            new TagCheckBox("鬥智", "48"),
            new TagCheckBox("惡役", "49"),
            new TagCheckBox("間諜", "50"),
            new TagCheckBox("治癒", "51"),
            new TagCheckBox("歡樂", "52"),
            new TagCheckBox("萌系", "53"),
            new TagCheckBox("末日", "54"),
            new TagCheckBox("大逃殺", "55"),
            new TagCheckBox("音樂", "56"),
            new TagCheckBox("美食", "57"),
            new TagCheckBox("性轉", "58"),
            new TagCheckBox("偽娘", "59"),
            new TagCheckBox("穿越", "60"),
            new TagCheckBox("童話", "61"),
            new TagCheckBox("轉生", "62"),
            new TagCheckBox("黑暗", "63"),
            new TagCheckBox("溫馨", "64"),
            new TagCheckBox("超自然", "65"),
            new TagCheckBox("青春", "66")
        );

        return new FilterList(
            new Filter.Header("注意：輸入關鍵詞搜尋時站點可能觸發驗證碼，篩選模式可直接瀏覽"),
            new OrderFilter(),
            new CategoryFilter(),
            new RegionFilter(),
            new YearFilter(),
            new StatusFilter(),
            new AnimeFilter(),
            new QualityFilter(),
            new UpdateFilter(),
            new AwardFilter(),
            new TagGroup(tags)
        );
    }

    private static abstract class PairSelectFilter extends Filter.Select<String> {
        private final String[] values;

        PairSelectFilter(String name, String[] labels, String[] values, int defaultIndex) {
            super(name, labels, defaultIndex);
            this.values = values;
        }

        String selectedValue() {
            int idx = getState();
            if (idx < 0 || idx >= values.length) return values[0];
            return values[idx];
        }
    }

    private static final class OrderFilter extends PairSelectFilter {
        OrderFilter() {
            super(
                "排序方式",
                new String[] { "最近更新", "最新入庫", "周點擊", "月點擊", "周推薦", "月推薦", "周鮮花", "月鮮花", "字數", "收藏數" },
                new String[] { "lastupdate", "postdate", "weekvisit", "monthvisit", "weekvote", "monthvote", "weekflower", "monthflower", "words", "goodnum" },
                0
            );
        }
    }

    private static final class CategoryFilter extends PairSelectFilter {
        CategoryFilter() {
            super(
                "作品分類",
                new String[] { "全部", "奇幻冒險", "戰鬥熱血", "懸疑驚悚", "校園青春", "愛情浪漫", "職場都市", "歷史文化", "科幻未來", "奇異幻想", "治癒溫馨", "末日生存", "其他分類" },
                new String[] { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12" },
                0
            );
        }
    }

    private static final class RegionFilter extends PairSelectFilter {
        RegionFilter() {
            super(
                "文庫地區",
                new String[] { "不限", "日本", "韓國", "港台", "歐美", "大陸" },
                new String[] { "0", "1", "2", "3", "4", "5" },
                0
            );
        }
    }

    private static final class YearFilter extends PairSelectFilter {
        YearFilter() {
            super(
                "發表年代",
                new String[] {
                    "不限", "2026年", "2025年", "2024年", "2023年", "2022年", "2021年", "2020年",
                    "2019年", "2018年", "2017年", "2016年", "2015年", "2014年", "2013年", "2012年",
                    "2011年", "2010年", "00年代", "90年代", "80年代", "更早"
                },
                new String[] {
                    "0", "2026", "2025", "2024", "2023", "2022", "2021", "2020",
                    "2019", "2018", "2017", "2016", "2015", "2014", "2013", "2012",
                    "2011", "2010", "2000", "1990", "1980", "1970"
                },
                0
            );
        }
    }

    private static final class StatusFilter extends PairSelectFilter {
        StatusFilter() {
            super(
                "連載狀態",
                new String[] { "不限", "連載", "完結" },
                new String[] { "0", "1", "2" },
                0
            );
        }
    }

    private static final class AnimeFilter extends PairSelectFilter {
        AnimeFilter() {
            super(
                "是否動畫",
                new String[] { "不限", "已動畫化", "未動畫化" },
                new String[] { "0", "1", "2" },
                0
            );
        }
    }

    private static final class QualityFilter extends PairSelectFilter {
        QualityFilter() {
            super(
                "是否輕改",
                new String[] { "不限", "輕改漫畫", "普通漫畫" },
                new String[] { "0", "1", "2" },
                0
            );
        }
    }

    private static final class UpdateFilter extends PairSelectFilter {
        UpdateFilter() {
            super(
                "更新時間",
                new String[] { "不限", "三日內", "七日內", "半月內", "一月內" },
                new String[] { "0", "1", "2", "3", "4" },
                0
            );
        }
    }

    private static final class AwardFilter extends PairSelectFilter {
        AwardFilter() {
            super(
                "這本漫畫真厲害",
                new String[] {
                    "不限", "2027", "2026", "2025", "2024", "2023", "2022", "2021", "2020",
                    "2019", "2018", "2017", "2016", "2015", "2014", "2013", "2012", "2011",
                    "2010", "2009", "2008", "2007", "2006"
                },
                new String[] {
                    "0", "2027", "2026", "2025", "2024", "2023", "2022", "2021", "2020",
                    "2019", "2018", "2017", "2016", "2015", "2014", "2013", "2012", "2011",
                    "2010", "2009", "2008", "2007", "2006"
                },
                0
            );
        }
    }

    private static final class TagCheckBox extends Filter.CheckBox {
        final String tagValue;

        TagCheckBox(String name, String tagValue) {
            super(name, false);
            this.tagValue = tagValue;
        }
    }

    private static final class TagGroup extends Filter.Group<TagCheckBox> {
        TagGroup(List<TagCheckBox> tags) {
            super("作品主題（最多選 4 個）", tags);
        }
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    private static String extractImageUrl(Element img) {
        if (img == null) return "";
        String url = img.attr("data-src").trim();
        if (url.isEmpty() || url.contains("book-cover-no")) {
            url = img.attr("data-original").trim();
        }
        if (url.isEmpty() || url.contains("book-cover-no")) {
            url = img.attr("src").trim();
        }
        if (url.isEmpty() || url.contains("book-cover-no") || url.startsWith("data:")) {
            return "";
        }
        return absoluteUrl(url);
    }

    private static String cleanAuthorText(String raw) {
        if (raw == null) return "";
        return raw.replace("作者", "").replace("：", "").replace(":", "").trim();
    }

    private static String normalizeMangaUrl(String url) {
        String path = normalizePath(url);
        Matcher m = DETAIL_ID_PATTERN.matcher(path);
        if (m.find()) {
            return "/detail/" + m.group(1) + ".html";
        }
        return path;
    }

    private static String normalizePath(String url) {
        if (url == null) return "";
        String u = url.trim();
        if (u.startsWith(BASE_URL)) {
            u = u.substring(BASE_URL.length());
        } else if (u.startsWith("http://") || u.startsWith("https://")) {
            int idx = u.indexOf('/', u.indexOf("://") + 3);
            u = idx >= 0 ? u.substring(idx) : "/";
        }
        int q = u.indexOf('?');
        if (q >= 0) u = u.substring(0, q);
        if (!u.startsWith("/")) u = "/" + u;
        return u;
    }

    private static String absoluteUrl(String pathOrUrl) {
        if (pathOrUrl == null || pathOrUrl.trim().isEmpty()) return BASE_URL + "/";
        String u = pathOrUrl.trim();
        if (u.startsWith("http://") || u.startsWith("https://")) return u;
        if (u.startsWith("//")) return "https:" + u;
        if (!u.startsWith("/")) u = "/" + u;
        return BASE_URL + u;
    }

    private static String restoreLineBreaks(String rawHtml) {
        String sentinel = "__YM_NL__";
        String replaced = rawHtml
            .replaceAll("(?i)<br\\s*/?>", sentinel)
            .replaceAll("(?i)</p>", sentinel);
        String text = Jsoup.parse(replaced).text().replace("\u00a0", " ");
        String[] lines = text.split(Pattern.quote(sentinel));
        StringBuilder sb = new StringBuilder();
        for (String line : lines) {
            String trimmed = line.trim();
            if (trimmed.isEmpty()) continue;
            if (sb.length() > 0) sb.append('\n');
            sb.append(trimmed);
        }
        return sb.toString();
    }

    private static Integer tryParseInt(String s) {
        try {
            return Integer.parseInt(s);
        } catch (NumberFormatException ignored) {
            return null;
        }
    }

    private static String toAsciiDigits(String s) {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder(s.length());
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c >= '０' && c <= '９') {
                sb.append((char) (c - '０' + '0'));
            } else {
                sb.append(c);
            }
        }
        return sb.toString();
    }
}
