# Names managed by prepare.py. Never match arbitrary user-provided ONNX files.
model_names=dpdfnet_baseline.onnx
for variant in t1_fp32 t1_qint8 bt_fp32; do
    model_names="$model_names dpdfnet_baseline_$variant.onnx"
done
for n in 1 2 3 4 5 6 7 8 9 10; do
    model_names="$model_names dpdfnet_baseline_bt_t${n}_qint8.onnx"
done

remove_environment() {
    [ ! -L "$1" ] || return 1
    rm -f -- "$1/install.log" "$1/runtime"
    rm -rf -- "$1/packages" "$1/venv"
    if [ -d "$1/models" ] && [ ! -L "$1/models" ]; then
        for name in $model_names; do
            rm -f -- "$1/models/$name"
        done
        rmdir "$1/models" 2>/dev/null || :
    fi
    rmdir "$1" 2>/dev/null || :
}
