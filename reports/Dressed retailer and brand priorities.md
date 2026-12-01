# Build Dressed around useful retailer coverage

**Keep PacSun and Hollister as Dressed’s first assortment priorities, then add Nike and Urban Outfitters as structured-feed candidates and UNIQLO or American Eagle/Aerie for complementary clothing coverage.** PacSun provides a broad mix of labels; Hollister adds casual clothing and denim silhouettes that fit the intended experience. However, assortment priority and import readiness are different decisions. Nike and Urban Outfitters explicitly advertise affiliate product feeds, while PacSun’s specific feed availability and Hollister’s developer/catalog access remain unverified. User links and bounded SerpApi discovery can feed the shared staging system, but neither makes a discovered image automatically eligible for the matching index. The practical goal is a diverse set of validated, usable products rather than a large count of fetched pages.

Research checked **November 24, 2026**, focused on US use. PacSun and Hollister are user-selected priorities; expansion waves below are recommendations. No retailer crawl, paid search, account application, outreach, or configuration change occurred during this research. Current inventory, prices, extraction success, and Dressed-specific matching quality were not measured.

## PacSun and Hollister justify first-wave attention

PacSun’s men’s and women’s navigation covers denim, tops, hoodies, knitwear, jackets, footwear, and accessories. Its brand directory includes Pacsun alongside labels such as Levi’s, adidas, New Balance, Converse, Vans, Fear of God ESSENTIALS, John Galt, Edikted, and Dickies. That makes it valuable both for everyday outfit coverage and for testing retailer-versus-brand filtering. Directory inclusion does not establish comprehensive stock for every label. ([Men’s assortment](https://www.pacsun.com/mens/), [women’s assortment](https://www.pacsun.com/womens/), [brand directory](https://www.pacsun.com/brands/))

PacSun’s official footer links to an Impact affiliate application. Impact supports catalog downloads for partners who have joined brands that supply catalogs, but that network capability does not establish PacSun’s actual feed availability or Dressed’s eligibility. PacSun’s published terms also restrict systematic extraction and automated access, so broad crawling should not be enabled merely because its pages are readable. The next access step is to verify its product-data partnership route, including native-app display, imagery, and refresh/removal requirements. ([PacSun affiliate link](https://www.pacsun.com/content/site-map.html), [Impact catalog access](https://help.impact.com/partner/what-would-you-like-to-learn-about/platform-features/marketing-content/product-marketplace-and-catalogs/download-product-catalogs-as-a-partner), [PacSun terms](https://www.pacsun.com/company/terms-of-use.html))

Hollister is a useful complementary target for jeans, hoodies, tees/camis, knitwear, dresses/skirts, and jackets. Its denim navigation distinguishes several silhouettes, including baggy, straight, bootcut, and flare. Start by sampling those differences rather than counting every size URL as another useful matching candidate. Its official Style Hub is a creator affiliate program; the application asks for a public social profile and follower threshold. **That is not evidence of a public product API or bulk feed.** ([Hollister assortment](https://www.hollisterco.com/shop/us/womens-bottoms?originalStore=am), [Style Hub application](https://community.hollisterco.com/account/create))

Hollister also exposed a concrete integration issue: research requests to US URLs redirected to other regional storefronts, including euro- and Australian-dollar content. This describes the research tool’s observed responses, not every user’s experience. The importer must record requested market, final destination, stated currency, and variant independently; `/us` in an input URL cannot justify forcing USD into a record. ([US storefront](https://www.hollisterco.com/shop/us), [US category request](https://www.hollisterco.com/shop/us/womens-bottoms?originalStore=am))

## Expand by coverage and access, not name recognition alone

The proposed shortlist balances casual clothing, basics, multi-brand fashion, denim, and footwear. It is a product-design judgment based on assortment and access signals, **not a measured ranking of campus popularity**.

| Priority | Source | Coverage contribution | Verified access signal and remaining uncertainty |
| --- | --- | --- | --- |
| User priority | PacSun | Casual/streetwear, denim, graphics, multiple brands | Official Impact route; PacSun feed and image-index use unconfirmed. |
| User priority | Hollister | Denim silhouettes, casual tops, hoodies, layers | Creator program; bulk catalog/API access unconfirmed. |
| First expansion | Nike | Footwear and sportswear | Official US program advertises an automated product feed through CJ after acceptance. Native-app/image-index terms still need review. |
| First expansion | Urban Outfitters | Multi-brand apparel and styling variety | Official affiliate page explicitly offers a product feed and links to LinkShare signup. Access and downstream image use remain conditional. |
| First expansion | UNIQLO | Basics, knitwear, outerwear, simpler silhouettes | Assortment verified; public US feed/API access not verified in this research. |
| First expansion | American Eagle / Aerie | Denim fits, casual clothing, athleisure | Assortment verified; feed/API access unverified. Keep AE, Aerie, and OFFLINE identities distinct. |
| Second expansion | Levi’s | Denim washes/fits and jackets | Publisher/affiliate application exists; feed not confirmed. |
| Second expansion | adidas | Additional footwear and sportswear | Official Impact affiliate route; feed not confirmed. |
| Second expansion | Abercrombie & Fitch | Proposed everyday/occasionwear complement | Creator program exists; category sample and product-data access still needed. |
| Later breadth | H&M, Zara, ASOS | Broad apparel, tailoring, occasionwear, partner brands | Relevant assortment signals; US catalog access and reuse contracts unverified. |

Nike and Urban Outfitters are especially useful engineering candidates because their first-party pages explicitly name product feeds. This is stronger evidence than an influencer-only signup. Levi’s and adidas offer plausible partnership routes, but their reviewed official pages do not confirm a feed. ([Nike affiliate program](https://www.nike.com/help/a/nike-affiliate-program/app), [Urban Outfitters affiliate program](https://www.urbanoutfitters.com/help/affiliate), [Levi’s affiliate program](https://www.levi.com/US/en_US/features/affiliate-program), [adidas affiliate program](https://www.adidas.com/us/help/us-company-information/what-is-our-affiliate-program))

UNIQLO’s broad basics/layering assortment and AE/Aerie’s denim/activewear offer useful contrasts to the user-selected sources. H&M, Zara, and ASOS can follow if the coverage audit shows unresolved garment types rather than simply repeating inventory already represented. ASOS explicitly combines its own and partner brands, reinforcing the need for separate retailer and brand identities. ([UNIQLO US](https://www.uniqlo.com/us/en/), [American Eagle US](https://www.ae.com/us/en), [OFFLINE assortment](https://www.ae.com/us/en/c/aerie/activewear/cat1090003), [H&M US](https://www2.hm.com/en_us/index.html), [Zara collections](https://www.zara.com/us/en/woman-collections-l2158.html), [ASOS strategy](https://www.asosplc.com/about-us/our-strategy/))

## Preserve brand identity across retailer offers

A product can be `brand=Levi’s, retailer=PacSun`; another offer for an independently verified identical product can be `brand=Levi’s, retailer=Levi’s`. A brand search should find both eligible offers, while a retailer filter selects the purchase destination. Matching titles or photographs alone should not merge product identities or variants.

Likewise, preserve `brand=Gilly Hicks, retailer=Hollister` when the source supports it. The current corporate filing distinguishes an Abercrombie family from a Hollister family that includes Gilly Hicks. Shared corporate ownership is not a reason to make Abercrombie an alias of Hollister. ([Fiscal-2025 corporate filing](https://abercrombieandfitchcompany.gcs-web.com/static-files/80bc8310-fd43-488f-a0c8-56bcd15445a2))

An initial brand vocabulary can include the directory-backed PacSun labels above, Hollister, Gilly Hicks, American Eagle, Aerie, OFFLINE, UNIQLO, Nike, adidas, and Levi’s. Treat that as normalization vocabulary, not a claim that every brand is already imported or approved. Aliases, collaborations, and exclusive collections require source-backed mapping.

## Prove a bounded source trial before enabling collection

The existing shared intake and scheduled discovery system provides a place to compare sources without creating separate databases for each retailer. Keep PacSun/Hollister as priority candidates, select Nike or Urban Outfitters for a feed-access investigation, and select UNIQLO or AE/Aerie for a complementary assortment sample. The [import runbook](../backend/catalog/IMPORTS.md) describes the local implementation and remaining live integration boundaries.

A proposed trial uses **ten representative links per selected source** and a small fixed set of search queries, with a separately approved request budget. Include a sale item, unavailable item, several colors/sizes, and ambiguous variants. Suggested query families are “Pacsun baggy jeans,” “Pacsun graphic tee,” “Hollister cardigan,” “Hollister jacket,” and footwear queries for the chosen supplemental source. These are unexecuted examples; mentioning a retailer in a query does not guarantee the returned merchant.

Score direct destination correctness, locale/currency fidelity, supported metadata, duplicate rate, useful image diversity, and source-use status. Track approved and indexed listings separately from received links. No reviewed program explicitly grants Dressed permission to cache merchant images or compute/store embeddings, so confirm those rights alongside native-app display before promoting imagery into matching. Affiliate acceptance is not a substitute for that check.

The useful expansion rule is whether a source fills gaps in held-out garment queries. Prioritize a new shoe silhouette or missing outerwear family over another hundred near-identical tees. Internal product search should use approved catalog data immediately; external discovery supplies staged additions that improve later searches after review and indexing. This lets user demand guide growth while preserving honest “similar product” results and source-specific operating limits.
