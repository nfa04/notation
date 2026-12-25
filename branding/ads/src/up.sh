# up.sh SESSION LOCAL REMOTE: upload that repeats until the checksum on the other side is right
m=$(md5sum < "$2" | cut -c1-32); for i in 1 2 3 4; do timeout 90 colab upload -s $1 "$2" "$3" > /dev/null 2>&1; ~/notation-ads/src/c.sh $1 "md5sum $3" 2>/dev/null | grep -q $m && { echo "up ok $3"; exit 0; }; done; echo "UP FAILED $3"; exit 1
