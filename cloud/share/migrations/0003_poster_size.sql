-- The poster's pixel size, read from it when it is uploaded, so link previews are told the size of the image they show.
ALTER TABLE shares ADD COLUMN poster_width INTEGER;
ALTER TABLE shares ADD COLUMN poster_height INTEGER;
