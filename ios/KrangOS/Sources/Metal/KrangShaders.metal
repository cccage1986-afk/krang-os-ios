#include <metal_stdlib>
using namespace metal;

struct KrangVertexIn {
    float3 position [[attribute(0)]];
    float2 uv       [[attribute(1)]];
};

struct KrangVertexOut {
    float4 position [[position]];
    float2 uv;
    float3 worldPos;
};

struct KrangUniforms {
    float4x4 mvpMatrix;
    float4x4 modelMatrix;
    // params[0]: (time, depthScale, headParallaxX, headParallaxY)
    // params[1]: (gazeX, gazeY, blink, mouthOpen)
    // params[2]: (mouthWide, armLeft, armRight, waveAmt)
    // params[3]: (threatAmt, recoilAmt, contrast, wetSpec)
    // params[4]: (emoAngry, emoScheming, emoHappy, emoSurprised)
    // params[5]: (lightX, lightY, lightZ, isBackdrop)
    // params[6]: (tintR, tintG, tintB, bgScaleX)
    // params[7]: (bgScaleY, camPosX, camPosY, camPosZ)
    float4 params[8];
};

// Вершинный шейдер неподвижной задней коробки кабины с иллюминаторами
vertex KrangVertexOut krang_backdrop_vertex(
    KrangVertexIn in [[stage_in]],
    constant KrangUniforms &u [[buffer(1)]]
) {
    KrangVertexOut out;
    float3 pos = in.position;
    pos.x *= u.params[6].w;
    pos.y *= u.params[7].x;
    float4 world = u.modelMatrix * float4(pos, 1.0);
    out.worldPos = world.xyz;
    out.uv = in.uv;
    out.position = u.mvpMatrix * float4(pos, 1.0);
    return out;
}

fragment float4 krang_backdrop_fragment(
    KrangVertexOut in [[stage_in]],
    texture2d<float> bgTex [[texture(0)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float3 col = bgTex.sample(s, in.uv).rgb;
    return float4(col, 1.0);
}

// Вершинный шейдер 3D-скульптуры мозга Кренга (240x160 сетка с картой глубины и действиями рук)
vertex KrangVertexOut krang_sculpt_vertex(
    KrangVertexIn in [[stage_in]],
    constant KrangUniforms &u [[buffer(1)]],
    texture2d<float> depthTex [[texture(0)]],
    texture2d<float> masksTex [[texture(1)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    KrangVertexOut out;
    float2 uv = in.uv;
    float3 pos = in.position;

    float uTime = u.params[0].x;
    float uDepthScale = u.params[0].y;
    float2 uHeadParallax = u.params[0].zw;
    float uMouthOpen = u.params[1].w;
    float uArmLeft = u.params[2].y;
    float uArmRight = u.params[2].z;
    float uWaveAmt = u.params[2].w;
    float uThreatAmt = u.params[3].x;
    float uRecoilAmt = u.params[3].y;
    float4 uEmotionVec = u.params[4];

    float depth = depthTex.sample(s, uv).r;
    float4 masks = masksTex.sample(s, uv);
    float jawMask = masks.g;
    float silMask = masks.a;

    // 1. Объём тела Кренга по карте глубины
    pos.z += depth * uDepthScale;

    // 2. 3D-параллакс мозга относительно неподвижной кабины
    pos.x -= uHeadParallax.x * depth * 0.22 * silMask;
    pos.y -= uHeadParallax.y * depth * 0.18 * silMask;

    // 3. Органическое дыхание
    float breath = sin(uTime * 2.1) * 0.011 * silMask;
    pos.y += breath;
    pos.z += breath * 1.2;

    // 4. Выдвижение подбородка вперёд при речи
    pos.z += jawMask * uMouthOpen * 0.018;

    // 5. Выразительные действия передних рук-щупалец (дыхание, слежение, взмах wave, угроза threaten)
    float leftArmMask = smoothstep(0.35, 0.12, uv.x) * smoothstep(0.42, 0.08, uv.y) * silMask;
    float rightArmMask = smoothstep(0.65, 0.88, uv.x) * smoothstep(0.42, 0.08, uv.y) * silMask;

    float waveSwing = sin(uTime * 10.5) * uWaveAmt;
    float threatShake = sin(uTime * 19.0) * uThreatAmt * 0.018;

    pos.x += leftArmMask * (waveSwing * 0.055);
    pos.y += leftArmMask * (sin(uTime * 2.5) * 0.012 + uArmLeft * 0.052 + uWaveAmt * 0.055 + uThreatAmt * 0.065 + threatShake);
    pos.z += leftArmMask * (uArmLeft * 0.04 + uWaveAmt * 0.05 + uThreatAmt * 0.075);

    pos.x += rightArmMask * (waveSwing * 0.068);
    pos.y += rightArmMask * (cos(uTime * 2.5) * 0.012 + uArmRight * 0.052 + uWaveAmt * 0.075 + uThreatAmt * 0.065 - threatShake);
    pos.z += rightArmMask * (uArmRight * 0.04 + uWaveAmt * 0.065 + uThreatAmt * 0.075);

    // Отшатывание назад при слишком близкой ладони или тапе по стеклу
    pos.z -= silMask * uRecoilAmt * 0.095;

    // 6. Мимика надбровных дуг
    float browBand = smoothstep(0.37, 0.44, uv.y) * smoothstep(0.56, 0.48, uv.y) * silMask;
    float centerDist = abs(uv.x - 0.5);
    float innerBrow = smoothstep(0.18, 0.02, centerDist) * browBand;
    pos.y += innerBrow * (-uEmotionVec.x * 0.022 - uEmotionVec.y * 0.014 + uEmotionVec.z * 0.016 + uEmotionVec.w * 0.028);
    pos.z += browBand * (uEmotionVec.x * 0.016);

    float4 worldPosition = u.modelMatrix * float4(pos, 1.0);
    out.worldPos = worldPosition.xyz;
    out.uv = uv;
    out.position = u.mvpMatrix * float4(pos, 1.0);
    return out;
}

// Фрагментный шейдер 3D-Кренга: челюсть с клыками, 3D-язык, взгляд зрачков, веки и влажные блики
fragment float4 krang_sculpt_fragment(
    KrangVertexOut in [[stage_in]],
    constant KrangUniforms &u [[buffer(1)]],
    texture2d<float> albedoTex   [[texture(0)]],
    texture2d<float> lowerJawTex [[texture(1)]],
    texture2d<float> normalTex   [[texture(2)]],
    texture2d<float> masksTex    [[texture(3)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 vUv = in.uv;

    float2 uGaze = u.params[1].xy;
    float uBlink = u.params[1].z;
    float uMouthOpen = u.params[1].w;
    float uMouthWide = u.params[2].x;
    float uContrast = u.params[3].z;
    float uWetSpec = u.params[3].w;
    float4 uEmotionVec = u.params[4];
    float3 uLightPos = u.params[5].xyz;
    float3 uTintColor = u.params[6].rgb;
    float3 cameraPos = u.params[7].yzw;

    float4 masks = masksTex.sample(s, vUv);
    float eyeMask = masks.r;
    float silMask = masks.a;

    float alpha = smoothstep(0.15, 0.55, silMask);
    if (alpha < 0.04) {
        discard_fragment();
    }

    float3 baseCol = albedoTex.sample(s, vUv).rgb;
    float3 mapN = normalTex.sample(s, vUv).xyz * 2.0 - 1.0;

    float xPx = vUv.x * 1024.0;
    float dxGum = (xPx - 505.0) / 195.0;
    float yUpperGumBottomPx = 536.0 - 26.0 * (dxGum * dxGum);
    float yUpperGumBottomUV = 1.0 - (yUpperGumBottomPx / 650.0);
    float dxMouth = (xPx - 505.0) / 218.0;
    float mouthWidthMask = clamp(1.0 - (dxMouth * dxMouth * dxMouth * dxMouth), 0.0, 1.0);
    float gapUV = uMouthOpen * (0.062 + uMouthWide * 0.01) * mouthWidthMask;

    // Слой 2: Полость рта и влажный 3D-язык при открытии пасти
    if (uMouthOpen > 0.02 && mouthWidthMask > 0.02 && vUv.y < yUpperGumBottomUV) {
        float cavityH = max(0.03, 0.055 + gapUV);
        float gapLocalY = clamp((yUpperGumBottomUV - vUv.y) / cavityH, 0.0, 1.0);
        float edgeFade = smoothstep(0.0, 0.28, mouthWidthMask) * smoothstep(0.0, 0.08, uMouthOpen) * (1.0 - masks.b);

        float3 throatCol = float3(0.06, 0.01, 0.02);
        float dxT = (xPx - 505.0) / 138.0;
        float dyT = (gapLocalY - 0.65) / 0.42;
        float tongueShape = 1.0 - (dxT * dxT + dyT * dyT);
        float tongueMask = smoothstep(0.0, 0.25, tongueShape) * smoothstep(0.22, 0.48, gapLocalY);
        float dxG = (xPx - 505.0) / 14.0;
        float groove = exp(-(dxG * dxG)) * 0.25;
        float tongueShade = clamp(0.65 + (1.0 - gapLocalY) * 0.45 - groove, 0.3, 1.2);
        float3 tongueCol = float3(0.68, 0.22, 0.30) * tongueShade;
        float tSpec = max(0.0, tongueShape);
        tongueCol += float3(1.0, 0.85, 0.9) * (tSpec * tSpec * tSpec) * 0.35;

        float3 mouthInner = mix(throatCol, tongueCol, tongueMask);
        mouthInner *= smoothstep(0.0, 0.16, gapLocalY) * 0.8 + 0.2;
        baseCol = mix(baseCol, mouthInner, edgeFade);
    }

    // Слой 3: Подвижная нижняя челюсть с клыками
    if (mouthWidthMask > 0.01 && vUv.y < yUpperGumBottomUV + 0.06) {
        float2 jawSampleUV = float2(vUv.x, vUv.y + gapUV);
        if (jawSampleUV.y <= 1.0) {
            float4 lowerJaw = lowerJawTex.sample(s, jawSampleUV);
            if (lowerJaw.a > 0.02) {
                baseCol = mix(baseCol, lowerJaw.rgb, lowerJaw.a);
                mapN = mix(mapN, normalTex.sample(s, jawSampleUV).xyz * 2.0 - 1.0, lowerJaw.a);
            }
        }
    }

    // Слой 4: Зрачки, блики глаз и моргающие веки
    if (eyeMask > 0.05) {
        bool isLeft = vUv.x < 0.5;
        float2 eyeCenter = isLeft
            ? float2(377.0 / 1024.0, 1.0 - 422.0 / 650.0)
            : float2(639.0 / 1024.0, 1.0 - 428.0 / 650.0);

        float2 pupilPos = eyeCenter + uGaze * float2(0.028, 0.016);
        float2 dVec = (vUv - pupilPos) * float2(1.575, 1.0);
        float dist = length(dVec);

        float limbus = 1.0 - smoothstep(0.015, 0.025, dist);
        float pupilRadius = 0.016 + uEmotionVec.w * 0.004 - uEmotionVec.x * 0.002;
        float pupil = 1.0 - smoothstep(pupilRadius - 0.003, pupilRadius + 0.002, dist);

        float2 glintOffset = dVec - float2(-0.006, 0.007);
        float glint = 1.0 - smoothstep(0.003, 0.0065, length(glintOffset));

        float3 eyeCol = baseCol;
        eyeCol = mix(eyeCol, float3(0.22, 0.11, 0.32), limbus * 0.45);
        eyeCol = mix(eyeCol, float3(0.02, 0.015, 0.03), pupil);
        eyeCol += float3(0.95, 0.92, 1.0) * glint * 0.9;

        float eyeTopUV = isLeft ? (1.0 - 394.0 / 650.0) : (1.0 - 403.0 / 650.0);
        float eyeBotUV = isLeft ? (1.0 - 459.0 / 650.0) : (1.0 - 464.0 / 650.0);
        float lidEdge = mix(eyeTopUV + 0.004, eyeBotUV - 0.004, uBlink);
        float lidCover = smoothstep(lidEdge - 0.008, lidEdge + 0.004, vUv.y);
        float2 lidSampleUV = float2(vUv.x, eyeTopUV + 0.022 + (eyeTopUV - vUv.y) * 0.22);
        float3 bodySkinSample = albedoTex.sample(s, lidSampleUV).rgb;
        float lidFoldShade = 0.68 - smoothstep(lidEdge + 0.03, lidEdge, vUv.y) * 0.24;
        float3 lidSkinCol = bodySkinSample * lidFoldShade;
        float dlid = (vUv.y - lidEdge) / 0.009;
        float lidCrease = exp(-(dlid * dlid));
        lidSkinCol *= (1.0 - lidCrease * 0.45);
        eyeCol = mix(eyeCol, lidSkinCol, lidCover);
        eyeMask *= (1.0 - lidCover);

        baseCol = mix(baseCol, eyeCol, masks.r);
    }

    float3 N = normalize(mapN);
    float3 L = normalize(uLightPos - in.worldPos);
    float3 V = normalize(cameraPos - in.worldPos);
    float3 H = normalize(L + V);

    float diff = max(0.0, dot(N, L));
    float lightMod = 0.84 + diff * 0.28;

    float specPower = mix(22.0, 68.0, eyeMask);
    float spec = pow(max(0.0001, dot(N, H)), specPower) * uWetSpec;

    float rim = pow(1.0 - max(0.0, dot(N, V)), 2.8);
    float3 sssGlow = float3(0.85, 0.18, 0.34) * rim * 0.16;

    float3 finalCol = baseCol * lightMod * uTintColor;
    finalCol = (finalCol - 0.5) * uContrast + 0.5;
    finalCol += float3(1.0, 0.9, 0.92) * spec + sssGlow;

    return float4(clamp(finalCol, 0.0, 1.0), alpha);
}
