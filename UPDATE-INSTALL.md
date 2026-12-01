# Restore customer merchandise and testimonials

This overlay restores the customer-facing merchandise shop and the sample-review marquee using the current `main` branch source as its baseline.

## Upload these files to the matching paths in the repository

- `src/App.tsx`
- `src/style.css`
- `src/assets/za-merch-shirt.png`
- `src/assets/za-merch-sticker.jpeg`

In GitHub, open the repository, choose **Add file → Upload files**, drag the four files (keeping the folder paths), then commit the changes to `main`. Wait for the GitHub Pages workflow to finish successfully before refreshing the site.

## Supabase

No migration needs to be run for this restore. The existing merchandise catalog and shipping migration is already in the repository and was applied earlier. This update only restores the customer page UI and its existing checkout wiring.

## Reviews

The 20 review cards are explicitly labeled as illustrative sample reviews, not collected customer quotes. Replace them with real, permissioned customer reviews before presenting them as genuine testimonials.
