#!/usr/bin/env python3
"""Rebuild assets/textures/block_atlas.png, atlas_tiles.json, and lib/game/spec/block_textures.dart.

Packs every block texture cleanly from assets/textures/blocks/ into a fresh
64x64 grid of 32x32 tiles starting at index 0, fills the bottom-right null tile
(4095) with solid white so untextured blocks keep their flat colour, crops
animated strips to their first 32x32 frame, and pre-tints grayscale biome/ore
textures so foliage, grass, water, and custom metals render with accurate
colours.

    python3 tool/build_texture_atlas.py
"""

import json
import os

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEX = os.path.join(ROOT, "assets", "textures")
BLOCKS = os.path.join(TEX, "blocks")
ATLAS = os.path.join(TEX, "block_atlas.png")
MR_ATLAS = os.path.join(TEX, "block_mr_atlas.png")
EMISSIVE_ATLAS = os.path.join(TEX, "block_emissive_atlas.png")
DART_OUT = os.path.join(ROOT, "lib", "game", "spec", "block_textures.dart")
TILES_PER_SIDE = 64
TILE = 32
NULL_TILE = TILES_PER_SIDE * TILES_PER_SIDE - 1

# Minimum emissive boost (0..255) for self-luminous blocks whose MERS map is
# subtle or zero (e.g. lava_still, glowstone, end_portal) so HDR bloom picks them up.
EMISSIVE_FLOOR = {
    "lava_still": 230,
    "glowstone": 210,
    "gravity_core_tinted": 245,
    "end_portal": 220,
    "redstone_lamp_on": 160,
}

# Optional RGB multiply tints for grayscale or recoloured textures.
# Keyed by virtual texture name -> (source_file_stem, (r, g, b)).
TINTED = {
    "leaves_oak_tinted": ("leaves_oak_opaque", (0x62, 0xB8, 0x3C)),
    "leaves_spruce_tinted": ("leaves_spruce_opaque", (0x4E, 0x8C, 0x56)),
    "tall_grass_tinted": ("double_plant_grass_carried", (0x5E, 0xA8, 0x3A)),
    "water_tinted": ("water_still_grey", (0x3A, 0x76, 0xD8)),
    "adamantium_ore_tinted": ("diamond_ore", (0xB8, 0x86, 0xFF)),
    "adamantium_block_tinted": ("diamond_block", (0xB8, 0x86, 0xFF)),
    "steel_block_tinted": ("iron_block", (0xB4, 0xC0, 0xCE)),
    "gravity_core_tinted": ("glowstone", (0x52, 0xF0, 0xD8)),
}

# Block id -> {"top", "side", "bottom", optional "front"} texture names.
MAPPING = {
    "stone": {"top": "stone", "side": "stone", "bottom": "stone"},
    "cobblestone": {"top": "cobblestone", "side": "cobblestone", "bottom": "cobblestone"},
    "dirt": {"top": "dirt", "side": "dirt", "bottom": "dirt"},
    "grass": {"top": "grass_carried", "side": "grass_side_carried", "bottom": "dirt"},
    "sand": {"top": "sand", "side": "sand", "bottom": "sand"},
    "log": {"top": "log_oak_top", "side": "log_oak", "bottom": "log_oak_top"},
    "leaves": {"top": "leaves_oak_tinted", "side": "leaves_oak_tinted", "bottom": "leaves_oak_tinted"},
    "planks": {"top": "planks_oak", "side": "planks_oak", "bottom": "planks_oak"},
    "coal_ore": {"top": "coal_ore", "side": "coal_ore", "bottom": "coal_ore"},
    "water": {"top": "water_tinted", "side": "water_tinted", "bottom": "water_tinted"},
    "water_flow": {"top": "water_tinted", "side": "water_tinted", "bottom": "water_tinted"},
    "farmland": {"top": "farmland_dry", "side": "dirt", "bottom": "dirt"},
    "chest": {"top": "chest_top", "side": "chest_side", "bottom": "chest_top", "front": "chest_front"},
    "obsidian": {"top": "obsidian", "side": "obsidian", "bottom": "obsidian"},
    "portal": {"top": "end_portal", "side": "end_portal", "bottom": "end_portal"},
    "hellstone": {"top": "nether_brick", "side": "nether_brick", "bottom": "nether_brick"},
    "soul_sand": {"top": "soul_sand", "side": "soul_sand", "bottom": "soul_sand"},
    "glowstone": {"top": "glowstone", "side": "glowstone", "bottom": "glowstone"},
    "bedrock": {"top": "bedrock", "side": "bedrock", "bottom": "bedrock"},
    "lava": {"top": "lava_still", "side": "lava_still", "bottom": "lava_still"},
    "dark_stone": {"top": "blackstone_top", "side": "blackstone", "bottom": "blackstone_top"},
    "snow": {"top": "snow", "side": "snow", "bottom": "snow"},
    "gravel": {"top": "gravel", "side": "gravel", "bottom": "gravel"},
    "mud": {"top": "mud", "side": "mud", "bottom": "mud"},
    "ice": {"top": "ice", "side": "ice", "bottom": "ice"},
    "spruce_log": {"top": "log_spruce_top", "side": "log_spruce", "bottom": "log_spruce_top"},
    "spruce_leaves": {
        "top": "leaves_spruce_tinted",
        "side": "leaves_spruce_tinted",
        "bottom": "leaves_spruce_tinted",
    },
    "cactus": {"top": "cactus_top", "side": "cactus_side", "bottom": "cactus_bottom"},
    "melon": {"top": "melon_top", "side": "melon_side", "bottom": "melon_top"},
    "reeds": {"top": "reeds", "side": "reeds", "bottom": "reeds"},
    "tall_grass": {
        "top": "tall_grass_tinted",
        "side": "tall_grass_tinted",
        "bottom": "tall_grass_tinted",
    },
    "stone_bricks": {"top": "stonebrick", "side": "stonebrick", "bottom": "stonebrick"},
    "mossy_bricks": {
        "top": "stonebrick_mossy",
        "side": "stonebrick_mossy",
        "bottom": "stonebrick_mossy",
    },
    "glass": {"top": "glass", "side": "glass", "bottom": "glass"},
    "lamp": {"top": "redstone_lamp_off", "side": "redstone_lamp_off", "bottom": "redstone_lamp_off"},
    "lamp_lit": {"top": "redstone_lamp_on", "side": "redstone_lamp_on", "bottom": "redstone_lamp_on"},
    "tnt": {"top": "tnt_top", "side": "tnt_side", "bottom": "tnt_bottom"},
    "sandstone": {"top": "sandstone_top", "side": "sandstone_normal", "bottom": "sandstone_bottom"},
    "piston": {"top": "piston_inner", "side": "piston_side", "bottom": "piston_bottom"},
    "piston_e": {"top": "piston_side", "side": "piston_side", "bottom": "piston_side"},
    "piston_s": {"top": "piston_side", "side": "piston_side", "bottom": "piston_side"},
    "piston_w": {"top": "piston_side", "side": "piston_side", "bottom": "piston_side"},
    "piston_out": {"top": "piston_top_sticky", "side": "piston_inner", "bottom": "piston_bottom"},
    "piston_e_out": {"top": "piston_top_normal", "side": "piston_side", "bottom": "piston_bottom"},
    "piston_s_out": {"top": "piston_top_normal", "side": "piston_side", "bottom": "piston_bottom"},
    "piston_w_out": {"top": "piston_top_normal", "side": "piston_side", "bottom": "piston_bottom"},
    # F5 material ranks & F2/F6 gravity core.
    "iron_ore": {"top": "iron_ore", "side": "iron_ore", "bottom": "iron_ore"},
    "diamond_ore": {"top": "diamond_ore", "side": "diamond_ore", "bottom": "diamond_ore"},
    "adamantium_ore": {
        "top": "adamantium_ore_tinted",
        "side": "adamantium_ore_tinted",
        "bottom": "adamantium_ore_tinted",
    },
    "iron_block": {"top": "iron_block", "side": "iron_block", "bottom": "iron_block"},
    "diamond_block": {"top": "diamond_block", "side": "diamond_block", "bottom": "diamond_block"},
    "adamantium_block": {
        "top": "adamantium_block_tinted",
        "side": "adamantium_block_tinted",
        "bottom": "adamantium_block_tinted",
    },
    "steel_block": {"top": "steel_block_tinted", "side": "steel_block_tinted", "bottom": "steel_block_tinted"},
    "furnace": {
        "top": "furnace_top",
        "side": "furnace_side",
        "bottom": "furnace_top",
        "front": "furnace_front_off",
    },
    "gravity_core": {
        "top": "gravity_core_tinted",
        "side": "gravity_core_tinted",
        "bottom": "gravity_core_tinted",
    },
}


def load_source_image(stem):
    """Load a block texture (.png or .tga) as a 32x32 RGBA tile, cropping animated strips."""
    for ext in (".png", ".tga"):
        path = os.path.join(BLOCKS, stem + ext)
        if os.path.exists(path):
            img = Image.open(path).convert("RGBA")
            w, h = img.size
            if h > w:
                # Animated strip (e.g. water_still_grey 32x1024, lava_still 32x640): take frame 0.
                img = img.crop((0, 0, w, w))
            if img.size != (TILE, TILE):
                img = img.resize((TILE, TILE), Image.NEAREST)  # type: ignore[attr-defined]
            return img
    return None


def apply_tint(img, rgb):
    """Multiply image RGB channels by rgb (0..255), preserving alpha."""
    tr, tg, tb = rgb
    px = list(img.getdata())
    out = [
        ((r * tr) // 255, (g * tg) // 255, (b * tb) // 255, a)
        for (r, g, b, a) in px
    ]
    tinted = Image.new("RGBA", img.size)
    tinted.putdata(out)
    return tinted


def load_mers_for(stem):
    """Load companion Bedrock MERS map (<stem>_mers.tga/.png) as 32x32 RGBA, or None."""
    # Check texture_set.json first if present, else fall back to <stem>_mers.
    mers_stem = stem + "_mers"
    ts_path = os.path.join(BLOCKS, stem + ".texture_set.json")
    if os.path.exists(ts_path):
        try:
            with open(ts_path, "r", encoding="utf-8-sig") as fh:
                ts = json.load(fh)
            m = ts.get("minecraft:texture_set", {}).get("metalness_emissive_roughness_subsurface")
            if isinstance(m, str):
                mers_stem = m
        except Exception:
            pass
    return load_source_image(mers_stem)


# Explicit material classes so matte blocks (dirt, grass, stone, sand, wood,
# foliage, bricks, etc.) NEVER get specular/metallic sheen under sky IBL.
# Only genuine metals, gems, glass, ice, obsidian, water, and metallic ore/trim
# flecks receive non-zero specular reflectance (packed into MR atlas Red channel).
SOLID_METALS = {"iron_block", "steel_block_tinted"}
GEMS = {"diamond_block", "adamantium_block_tinted"}
ORE_SPECULAR_MASK = {"iron_ore", "diamond_ore", "adamantium_ore_tinted", "coal_ore"}
TRIM_METAL_MASK = {
    "piston_side",
    "piston_top_normal",
    "piston_top_sticky",
    "redstone_lamp_off",
    "redstone_lamp_on",
}
GLOSSY_DIELECTRICS = {
    "glass": (200, 20),       # (specular 0..255, min_roughness 0..255)
    "ice": (150, 64),
    "obsidian": (90, 128),
    "water_tinted": (190, 36),
}


def build_mr_and_emissive_tiles(base_img, mers_img, name):
    """Build packed PBR atlas tile (R=specular mask, G=roughness, B=metallic)
    and sRGB emissive tile. All natural matte blocks (dirt, grass, stone, wood,
    foliage, sand, etc.) are forced strictly matte (spec=0, metal=0, rough=255)."""
    base_px = list(base_img.getdata())
    mers_px = list(mers_img.getdata()) if mers_img is not None else None
    floor_e = EMISSIVE_FLOOR.get(name, 0)

    mr_out = []
    em_out = []
    for i, (br, bg, bb, ba) in enumerate(base_px):
        if mers_px is not None:
            m_metal, emis, m_rough, _ = mers_px[i]
        else:
            m_metal, emis, m_rough = 0, 0, 255

        if name in SOLID_METALS:
            spec = 220
            metal = max(140, m_metal)
            rough = max(84, m_rough)
        elif name in GEMS:
            spec = 235
            metal = 135
            rough = max(55, m_rough)
        elif name in GLOSSY_DIELECTRICS:
            spec, min_r = GLOSSY_DIELECTRICS[name]
            metal = 0
            rough = max(min_r, m_rough) if name != "glass" else min_r
        elif name in ORE_SPECULAR_MASK:
            # Keep the host stone completely matte; only glint on ore flecks.
            if m_metal >= 32 or m_rough < 145:
                spec = 190
                metal = m_metal if name in ("iron_ore", "coal_ore") else 80
                rough = max(55, m_rough)
            else:
                spec = 0
                metal = 0
                rough = 255
        elif name in TRIM_METAL_MASK:
            # Keep wood/stone/lamp face matte; only glint on metal trim pixels.
            if m_metal >= 48:
                spec = 175
                metal = m_metal
                rough = max(90, m_rough)
            else:
                spec = 0
                metal = 0
                rough = 255
        else:
            # Dirt, grass, stone, sand, wood, leaves, bricks, lava, etc.: strictly matte.
            spec = 0
            metal = 0
            rough = 255

        if floor_e > 0:
            luma = (br * 77 + bg * 150 + bb * 29) >> 8
            boost = (floor_e * max(64, luma)) // 255
            emis = max(emis, boost)

        # Packed MR+Spec atlas: R = specular, G = roughness, B = metallic.
        mr_out.append((spec, rough, metal, 255))
        if emis > 0:
            em_out.append(((br * emis) // 255, (bg * emis) // 255, (bb * emis) // 255, 255))
        else:
            em_out.append((0, 0, 0, 255))

    mr_tile = Image.new("RGBA", (TILE, TILE))
    mr_tile.putdata(mr_out)
    em_tile = Image.new("RGBA", (TILE, TILE))
    em_tile.putdata(em_out)
    return mr_tile, em_tile


def main():
    atlas = Image.new("RGBA", (TILES_PER_SIDE * TILE, TILES_PER_SIDE * TILE), (0, 0, 0, 0))
    mr_atlas = Image.new("RGBA", (TILES_PER_SIDE * TILE, TILES_PER_SIDE * TILE), (0, 255, 0, 255))
    em_atlas = Image.new("RGBA", (TILES_PER_SIDE * TILE, TILES_PER_SIDE * TILE), (0, 0, 0, 255))
    # Fill the null tile (bottom-right, index 4095) with solid white so untextured
    # blocks (stairs, slabs, fences, torches, rails, etc.) keep their flat colour.
    white = Image.new("RGBA", (TILE, TILE), (255, 255, 255, 255))
    null_xy = ((NULL_TILE % TILES_PER_SIDE) * TILE, (NULL_TILE // TILES_PER_SIDE) * TILE)
    atlas.paste(white, null_xy)
    mr_atlas.paste(Image.new("RGBA", (TILE, TILE), (0, 255, 0, 255)), null_xy)
    em_atlas.paste(Image.new("RGBA", (TILE, TILE), (0, 0, 0, 255)), null_xy)

    placed = {}
    next_idx = [0]
    mers_hits = [0]

    def place(name):
        if name in placed:
            return placed[name]
        if name in TINTED:
            stem, tint = TINTED[name]
            img = load_source_image(stem)
            if img is not None:
                img = apply_tint(img, tint)
        else:
            stem = name
            img = load_source_image(name)
        if img is None:
            placed[name] = None
            return None
        idx = next_idx[0]
        if idx >= NULL_TILE:
            raise SystemExit("atlas full")
        next_idx[0] += 1
        xy = ((idx % TILES_PER_SIDE) * TILE, (idx // TILES_PER_SIDE) * TILE)
        atlas.paste(img, xy)
        mers = load_mers_for(stem)
        if mers is not None:
            mers_hits[0] += 1
        mr_tile, em_tile = build_mr_and_emissive_tiles(img, mers, name)
        mr_atlas.paste(mr_tile, xy)
        em_atlas.paste(em_tile, xy)
        placed[name] = idx
        return idx

    tiles, unresolved = {}, []
    for block_id, roles in MAPPING.items():
        top = place(roles["top"])
        side = place(roles["side"])
        bottom = place(roles["bottom"])
        front = place(roles["front"]) if "front" in roles else None
        if top is None and side is None and bottom is None:
            unresolved.append(block_id)
            tiles[block_id] = [-1, -1, -1]
            continue
        fill = top if top is not None else side
        row = [
            -1 if top is None else top,
            -1 if (side if side is not None else fill) is None else (side if side is not None else fill),
            -1 if (bottom if bottom is not None else (side if side is not None else fill)) is None
            else (bottom if bottom is not None else (side if side is not None else fill)),
        ]
        if front is not None:
            row.append(front)
        tiles[block_id] = row

    atlas.save(ATLAS)
    mr_atlas.save(MR_ATLAS)
    em_atlas.save(EMISSIVE_ATLAS)
    with open(os.path.join(TEX, "atlas_tiles.json"), "w") as fh:
        json.dump({"tilesPerSide": TILES_PER_SIDE, "tileSize": TILE, "blocks": tiles}, fh, indent=1, sort_keys=True)

    # Also regenerate lib/game/spec/block_textures.dart so it never drifts from the atlas.
    lines = [
        "// Block -> atlas tiles [top, side, bottom] (or [top, side, bottom, front]),",
        "// generated by tool/build_texture_atlas.py into assets/textures/atlas_tiles.json.",
        "// Tile indices address a 64x64 grid of 32px tiles in assets/textures/block_atlas.png;",
        "// -1 means \"no texture\" (the mesher then points the face at the white null tile).",
        "",
        "const Map<String, List<int>> kBlockTiles = {",
    ]
    for block_id in sorted(tiles):
        lines.append(f"  '{block_id}': {tiles[block_id]},")
    lines.append("};")
    lines.append("")
    with open(DART_OUT, "w") as fh:
        fh.write("\n".join(lines))

    print(
        f"packed {sum(1 for v in placed.values() if v is not None)} textures ({mers_hits[0]} with MERS PBR maps) "
        f"into tiles 0..{next_idx[0] - 1}; unresolved: {unresolved or 'none'}"
    )


if __name__ == "__main__":
    main()
