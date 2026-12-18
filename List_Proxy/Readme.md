# 1. Update vá internetincome.sh vào tất cả Folder trong VPS
```
bash -n ~/internetIncome.sh && find ~ -maxdepth 3 -name "internetIncome.sh" -type f ! -path "$HOME/internetIncome.sh" -exec sh -c 'cp -n "$2" "$2.bak" && cp -f "$1" "$2" && chmod +x "$2" && echo "[OK] Updated $2"' _ "$HOME/internetIncome.sh" {} \;
```
