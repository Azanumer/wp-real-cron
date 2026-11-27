# WP Real Cron

Replace WordPress's visitor-triggered pseudo-cron with a real system cron — so scheduled posts, backups and plugin jobs run on time, even on low-traffic sites, and page loads stop paying for a `wp-cron.php` spawn check.

## The problem

WP-Cron is not a real cron. It only fires when somebody visits the site, so on a quiet site a post scheduled for 9:00 AM can publish at 11:47 AM — or sit as "Missed schedule" until the next visitor. Every page load also runs the cron spawn check.

## What the script does

`setup-real-cron.sh` does the whole switch in one run:

1. **Disables WP-Cron** — adds `define( 'DISABLE_WP_CRON', true );` to `wp-config.php` (timestamped backup first, inserted before "That's all, stop editing!").
2. **Installs a system cron job** for the web user (default `www-data`) that hits `wp-cron.php` every N minutes (default 5), guarded by `flock` so overlapping runs can never pile up.
3. **Verifies** by firing `wp-cron.php` once and reporting the HTTP status (expects 200).

Re-running the script replaces the old cron job instead of duplicating it.

## Usage

```bash
# Install (run as root / with sudo)
sudo ./setup-real-cron.sh --path /var/www/example.com --url https://example.com

# Every 2 minutes, cron user nginx instead of www-data
sudo ./setup-real-cron.sh --path /var/www/example.com --url https://example.com --interval 2 --user nginx

# Preview every change without touching anything
./setup-real-cron.sh --path /var/www/example.com --url https://example.com --dry-run

# Undo everything (removes the define + the cron job)
sudo ./setup-real-cron.sh --path /var/www/example.com --remove
```

The `--url` can be omitted when [wp-cli](https://wp-cli.org/) is installed — the script reads `siteurl` from the database itself.

The installed cron line looks like this (every 5 minutes):

```cron
# wp-real-cron: example.com
*/5 * * * * flock -n /tmp/wp-cron-example.com.lock curl -fsS -o /dev/null "https://example.com/wp-cron.php?doing_wp_cron" >/dev/null 2>&1
```

## Verifying it works

```bash
grep DISABLE_WP_CRON /var/www/example.com/wp-config.php
sudo crontab -u www-data -l | grep wp-cron
# Next scheduled event should fire within one interval — check with:
wp cron event list --path=/var/www/example.com
```

## Manual install

If you prefer to do it by hand, the one line you need is in [`wp-config-snippet.txt`](wp-config-snippet.txt) — add it to `wp-config.php` before "That's all, stop editing!", then add the cron line above to the web user's crontab.

## Notes

- The lock file lives in `/tmp` and is named after the site directory, so several sites on one server never collide.
- Don't set the interval below 1 minute — WP-Cron jobs are not designed for sub-minute firing.
- Pair with [wp-cron-monitor](https://github.com/Azanumer/wp-cron-monitor) to get alerted when a scheduled event goes overdue.

## License

MIT — see [LICENSE](LICENSE).
