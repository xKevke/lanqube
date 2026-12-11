package main

import (
	"strconv"
	"time"
)

func secs(v float64) time.Duration { return time.Duration(v * float64(time.Second)) }

func strconvF(v float64) string { return strconv.FormatFloat(v, 'f', 1, 64) }
