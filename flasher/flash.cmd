echo "=============================="
echo " QSPI flasher"
echo "=============================="

setenv img   image.bin
setenv addr  0x1000000
setenv vaddr 0x2000000

if load mmc 0:1 ${addr} ${img}; then
    echo "Image loaded: ${filesize} bytes"
else
    echo "FAIL: image not found on SD"
    while true; do sleep 5; done
fi

if sf probe 0 50000000 0; then
    echo "Flash detected"
else
    echo "FAIL: no QSPI flash"
    while true; do sleep 5; done
fi

echo "Erasing..."
if sf erase 0 +${filesize}; then
    echo "Erase OK"
else
    echo "FAIL: erase error"
    while true; do sleep 5; done
fi

echo "Writing..."
if sf write ${addr} 0 ${filesize}; then
    echo "Write OK"
else
    echo "FAIL: write error"
    while true; do sleep 5; done
fi

echo "Verifying..."
sf read ${vaddr} 0 ${filesize}
if cmp.b ${addr} ${vaddr} ${filesize}; then
    echo ""
    echo "############################"
    echo "#   DONE - VERIFIED OK     #"
    echo "#  power off, set JP->QSPI #"
    echo "############################"
else
    echo ""
    echo "!!!! VERIFY FAILED !!!!"
fi

while true; do sleep 5; done
