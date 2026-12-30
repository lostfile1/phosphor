package main

// Map share codes: a whole map as one line of text. "PHM1:" then the map
// text, gzip-compressed, in URL-safe base64 without padding. The game's map
// editor makes and reads the same codes (client/mapcode.gd).

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"errors"
	"io"
	"strings"
)

const MapCodePrefix = "PHM1:"

func EncodeMapCode(text string) string {
	var b bytes.Buffer
	w, _ := gzip.NewWriterLevel(&b, gzip.BestCompression)
	w.Write([]byte(text))
	w.Close()
	return MapCodePrefix + base64.RawURLEncoding.EncodeToString(b.Bytes())
}

// DecodeMapCode returns the map text in a code. Spaces and line breaks are
// ignored, so a code wrapped by a chat program still works.
func DecodeMapCode(code string) (string, error) {
	code = strings.Join(strings.Fields(code), "")
	if !strings.HasPrefix(code, MapCodePrefix) {
		return "", errors.New("not a map share code (they start with " + MapCodePrefix + ")")
	}
	packed, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(code[len(MapCodePrefix):], "="))
	if err != nil {
		return "", errors.New("that map share code is damaged (was it copied whole?)")
	}
	r, err := gzip.NewReader(bytes.NewReader(packed))
	if err != nil {
		return "", errors.New("that map share code is damaged (was it copied whole?)")
	}
	text, err := io.ReadAll(io.LimitReader(r, MaxMapSize+1))
	if err != nil {
		return "", errors.New("that map share code is damaged (was it copied whole?)")
	}
	if len(text) > MaxMapSize {
		return "", errors.New("the map in that code is too large")
	}
	return string(text), nil
}
