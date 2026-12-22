<!-- Page 1 -->
# Attention Is All You Need（OCR 学术论文精读样例）

> 本文档模拟 MinerU / Marker / Mathpix 等 OCR 工具解析后的多页学术论文 Markdown，包含多级目录、行内与多行 LaTeX 数学公式、GFM 与合并单元格 HTML 表格，以及**相对路径 / 含空格路径 / 中文及 Windows 反斜杠路径**的 OCR 插图。

## 1. 摘要与研究背景

主流序列转导模型通常基于复杂的循环神经网络（RNN）或卷积神经网络（CNN），包含编码器与解码器两部分。本研究提出了一种全新的极简网络架构——**Transformer**，完全基于注意力机制（Attention Mechanism），彻底摒弃了循环与卷积结构。

在 WMT 2014 英德翻译任务上，本模型取得了 **28.4 BLEU** 的成绩，相较此前最优集成模型提升超过 2 个 BLEU；在英法翻译任务上，仅用 8 块 GPU 训练 3.5 天即达到 **41.8 BLEU**，训练算力成本仅为文献中最佳模型的一小部分。

### 1.1 复杂度对比（GFM 表格 + 单元格内公式）

下表对比了不同神经层在序列长度为 $n$、表示维度为 $d$、卷积核大小为 $k$ 以及受限邻域大小为 $r$ 时的计算复杂度与路径长度：

| 网络层类型（Layer Type） | 每层计算复杂度 | 顺序操作次数 | 最大路径长度 |
| :--- | :---: | :---: | :---: |
| Self-Attention（自注意力） | $\mathcal{O}(n^2 \cdot d)$ | $\mathcal{O}(1)$ | $\mathcal{O}(1)$ |
| Recurrent（循环层） | $\mathcal{O}(n \cdot d^2)$ | $\mathcal{O}(n)$ | $\mathcal{O}(n)$ |
| Convolutional（卷积层） | $\mathcal{O}(k \cdot n \cdot d^2)$ | $\mathcal{O}(1)$ | $\mathcal{O}(\log_k(n))$ |
| Self-Attention (restricted) | $\mathcal{O}(r \cdot n \cdot d)$ | $\mathcal{O}(1)$ | $\mathcal{O}(n / r)$ |

可以看到，当序列长度 $n$ 小于表示维度 $d$ 时，自注意力层在每层计算量上显著快于循环层，并且任意两个位置之间的信息依赖路径长度为常数 $\mathcal{O}(1)$。

<!-- Page 2 -->
## 2. 模型架构与核心数学推导

Transformer 沿用了编码器–解码器（Encoder–Decoder）整体框架。编码器由 $N = 6$ 个相同层堆叠而成，每层包含多头自注意力机制与逐位置前馈网络，并辅以残差连接和层归一化：$\text{LayerNorm}(x + \text{Sublayer}(x))$。

![图 1：Transformer 编码器–解码器整体架构示意图](images/fig1_architecture.png)

*图 1：Transformer 模型整体架构（OCR 自动裁剪并锚定在第 2 页，悬停图片右上角支持跨页微调与编辑，单击可全屏缩放预览）。*

### 2.1 缩放点积注意力（Scaled Dot-Product Attention）

输入由维度为 $d_k$ 的查询（Queries）与键（Keys），以及维度为 $d_v$ 的值（Values）组成。我们在点积结果上除以缩放因子 $\sqrt{d_k}$，以防止维度较大时 Softmax 函数进入梯度极小的饱和区：

$$
\text{Attention}(Q, K, V) = \text{softmax}\!\left(\frac{Q K^{\top}}{\sqrt{d_k}}\right) V
$$

### 2.2 多头注意力（Multi-Head Attention）

多头机制允许模型在不同位置同时关注来自不同表示子空间的信息。其多行矩阵展开定义如下（双击下方任意公式块即可即时修改 LaTeX 源码）：

$$
\begin{aligned}
\text{MultiHead}(Q, K, V) &= \text{Concat}(\text{head}_1, \dots, \text{head}_h)\, W^{O} \\
\text{where}\quad \text{head}_i &= \text{Attention}\!\left(Q W_i^{Q},\; K W_i^{K},\; V W_i^{V}\right)
\end{aligned}
$$

其中投影参数矩阵满足 $W_i^{Q} \in \mathbb{R}^{d_{\text{model}} \times d_k}$、$W_i^{K} \in \mathbb{R}^{d_{\text{model}} \times d_k}$、$W_i^{V} \in \mathbb{R}^{d_{\text{model}} \times d_v}$ 以及 $W^{O} \in \mathbb{R}^{h d_v \times d_{\text{model}}}$。本工作中采用 $h = 8$ 个并行注意力头，且 $d_k = d_v = d_{\text{model}} / h = 64$。

{2}------------------------------------------------
## 3. 位置编码与注意力可视化

由于模型不包含循环与卷积操作，为了让序列能够利用词元（Token）的相对或绝对位置信息，我们在编码器与解码器底部的输入嵌入中注入了基于正弦与余弦函数的位置编码（Positional Encoding）：

\begin{equation}
PE_{(pos, 2i)} = \sin\!\left(\frac{pos}{10000^{2i / d_{\text{model}}}}\right), \qquad
PE_{(pos, 2i+1)} = \cos\!\left(\frac{pos}{10000^{2i / d_{\text{model}}}}\right)
\end{equation}

学习率调度采用带 Warmup 阶段的分段变化策略，当步数 $\text{step}$ 增加时学习率按如下规律动态调整：

$$
lrate = d_{\text{model}}^{-0.5} \cdot \min\!\left(\text{step}^{-0.5},\; \text{step} \cdot \text{warmup\_steps}^{-1.5}\right)
$$

### 3.1 自注意力权重分布热力图（HTML 图片标签 + 含空格路径）

下方的 OCR 插图采用原始 HTML `<p align="center"><img ...></p>` 语法且文件名包含空格，CoypuMD 自动完成路径解码、居中排版并将图注严格锁定在第 3 页内：


### 3.2 交叉学科扩展：化学反应式与分段函数测试

除常规数学公式外，CoypuMD 内置离线 `mhchem` 化学扩展与分段矩阵排版，适合理工与生物医药类 OCR 文献阅读：

$$
\ce{2H2O2 ->[MnO2] 2H2O + O2 ^}, \qquad
f(x) = \begin{cases}
x, & x > 0 \\
\alpha (e^x - 1), & x \le 0
\end{cases}
$$

<!-- 第 4 页 -->

<p align="center"><img src="images/fig2 attention heatmap.png" width="90%" alt="Attention Weight Heatmap" /></p>

*图 2：第 5 层第 3 个注意力头的自注意力权重热力图，可清晰观察到代词 "its" 对长距离主语 "law" 的显著指代关联（权重 0.49）。*

## 4. 实验结果与复杂 OCR 表格还原

OCR 工具（如 MinerU、PaddleOCR、Docling）在识别论文中的跨行/跨列复杂表格时，通常会输出原生 HTML `<table>`。CoypuMD 完整支持 `rowspan` / `colspan` 以及表格单元格内的 LaTeX 公式渲染：

<table>
  <caption>表 2：WMT 2014 机器翻译基准测试结果汇总（支持合并单元格与单元格公式）</caption>
  <thead>
    <tr>
      <th rowspan="2">模型名称 (Model)</th>
      <th colspan="2" style="text-align:center;">BLEU 评分</th>
      <th colspan="2" style="text-align:center;">训练算力开销 (FLOPs)</th>
    </tr>
    <tr>
      <th style="text-align:center;">EN–DE</th>
      <th style="text-align:center;">EN–FR</th>
      <th style="text-align:center;">EN–DE</th>
      <th style="text-align:center;">EN–FR</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>ByteNet (Kalchbrenner et al.)</td>
      <td style="text-align:center;">23.75</td>
      <td style="text-align:center;">—</td>
      <td style="text-align:center;">—</td>
      <td style="text-align:center;">—</td>
    </tr>
    <tr>
      <td>GNMT + RL (Wu et al.)</td>
      <td style="text-align:center;">24.60</td>
      <td style="text-align:center;">39.92</td>
      <td style="text-align:center;">$2.3 \times 10^{19}$</td>
      <td style="text-align:center;">$1.4 \times 10^{20}$</td>
    </tr>
    <tr>
      <td>ConvS2S (Gehring et al.)</td>
      <td style="text-align:center;">25.16</td>
      <td style="text-align:center;">40.46</td>
      <td style="text-align:center;">$9.6 \times 10^{18}$</td>
      <td style="text-align:center;">$1.5 \times 10^{20}$</td>
    </tr>
    <tr>
      <td><strong>Transformer (base model)</strong></td>
      <td style="text-align:center;"><strong>27.30</strong></td>
      <td style="text-align:center;"><strong>38.10</strong></td>
      <td style="text-align:center;">$3.3 \times 10^{18}$</td>
      <td style="text-align:center;">$3.3 \times 10^{18}$</td>
    </tr>
    <tr>
      <td><strong>Transformer (big)</strong></td>
      <td style="text-align:center;"><strong>28.40</strong></td>
      <td style="text-align:center;"><strong>41.80</strong></td>
      <td style="text-align:center;">$2.3 \times 10^{19}$</td>
      <td style="text-align:center;">$2.3 \times 10^{19}$</td>
    </tr>
  </tbody>
</table>

### 4.1 中文路径与反斜杠路径兼容性验证

下方图片故意使用 Windows OCR 常见的**反斜杠 + 中文文件名**路径 `images\图3_性能对比曲线.png`，验证 CoypuMD 在 macOS 上无需手动修改即可精准定位并显示在第 4 页：

![图 3：WMT14 英德任务不同模型随训练步数的 BLEU 曲线对比](images\图3_性能对比曲线.png)

*图 3：Transformer (Big / Base) 与 ConvS2S 基线在不同训练步数下的 BLEU 指标演进曲线。*

## 5. 核心实现代码片段

```python
import math
import torch
import torch.nn.functional as F

def scaled_dot_product_attention(q, k, v, mask=None):
    """计算缩放点积注意力：softmax(Q K^T / sqrt(d_k)) V"""
    d_k = q.size(-1)
    scores = torch.matmul(q, k.transpose(-2, -1)) / math.sqrt(d_k)
    if mask is not None:
        scores = scores.masked_fill(mask == 0, float("-inf"))
    attn = F.softmax(scores, dim=-1)
    return torch.matmul(attn, v), attn
```
