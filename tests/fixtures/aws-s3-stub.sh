#!/bin/bash
# A stand-in for the aws command, as far as cipi storage asks: a bucket's lifecycle and CORS rules,
# and its objects copied to a folder and back. A bucket is the folder $AWS_STUB_OBJECTS/<bucket>;
# its rules are files beside it. Every call is written to $AWS_STUB_LOG, with the key it was made with.
echo "key=${AWS_ACCESS_KEY_ID:-} $*" >> "${AWS_STUB_LOG:-/dev/null}"
args=("$@"); bucket=""; body=""
for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in --bucket) bucket="${args[i+1]}" ;; --lifecycle-configuration|--cors-configuration) body="${args[i+1]}" ;; esac
done
rules="${AWS_STUB_OBJECTS}/.rules"; mkdir -p "$rules"
case " $* " in
    *" s3api put-bucket-lifecycle-configuration "*) [[ -d "${AWS_STUB_OBJECTS}/${bucket}" ]] || exit 254; printf '%s' "$body" > "${rules}/${bucket}.lifecycle" ;;
    *" s3api get-bucket-lifecycle-configuration "*) [[ -f "${rules}/${bucket}.lifecycle" ]] && cat "${rules}/${bucket}.lifecycle" || exit 254 ;;
    *" s3api delete-bucket-lifecycle "*) rm -f "${rules}/${bucket}.lifecycle" ;;
    *" s3api put-bucket-cors "*) printf '%s' "$body" > "${rules}/${bucket}.cors" ;;
    *" s3api get-bucket-cors "*) [[ -f "${rules}/${bucket}.cors" ]] && cat "${rules}/${bucket}.cors" || exit 254 ;;
    *" s3api delete-bucket-cors "*) rm -f "${rules}/${bucket}.cors" ;;
    *" s3 sync "*)
        src=""; dst=""
        for a in "${args[@]}"; do case "$a" in s3://*|/*) if [[ -z "$src" && "$a" != --* ]]; then src="$a"; elif [[ -z "$dst" ]]; then dst="$a"; fi ;; esac; done
        [[ -n "${AWS_STUB_SYNC_FAILS:-}" ]] && { echo "fatal error: An error occurred (QuotaExceeded)" >&2; exit 1; }
        s="${src/#s3:\/\//${AWS_STUB_OBJECTS}/}"; d="${dst/#s3:\/\//${AWS_STUB_OBJECTS}/}"
        [[ -d "$s" ]] || { echo "fatal error: NoSuchBucket" >&2; exit 1; }
        mkdir -p "$d" && cp -a "$s/." "$d/" ;;
    *) exit 0 ;;
esac
exit 0
