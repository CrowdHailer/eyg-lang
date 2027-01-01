A cache holds 3 keys. Requesting a key that is in the cache is a hit. Requesting any other key is a miss and adds it, first removing the least recently requested key if the cache is full.
`requests.txt` has one line of keys separated by spaces, process them from left to right starting with an empty cache.
Return a record `{hits, cache}` where cache is the list of keys at the end, most recently requested first.
